(* See the interface. *)

module Field = Json_decode_fields
module Owner = Masc_cli_owner_upgrade
module Remote = Masc_cli_runtime_config_remote
module Upgrade = Server_upgrade_preparation

open Result.Syntax
let now_ms () = int_of_float (Unix.gettimeofday () *. 1000.)

(* ---- what the list of PATs says ---- *)

type status =
  | Open
  | Expired
  | Revoked
  | Revocation_pending
  | Unknown

let status_label = function
  | Open -> "open"
  | Expired -> "expired"
  | Revoked -> "revoked"
  | Revocation_pending -> "revocation_pending"
  | Unknown -> "unknown"
;;

let status_of_label = function
  | "open" -> Ok Open
  | "expired" -> Ok Expired
  | "revoked" -> Ok Revoked
  | "revocation_pending" -> Ok Revocation_pending
  | "unknown" -> Ok Unknown
  | label -> Error (Printf.sprintf "%S is not a status of a PAT" label)
;;

type pat =
  { pat_id : Authz_types.Pat_id.t
  ; name : string option
  ; status : status
  ; issued_at_ms : int
  ; expires_at_ms : int option
  ; last_used_at_ms : int option
  ; client : string option
  }

type listing =
  { recorded_since_ms : int option
  ; pats : pat list
  }

let pat_of_json json =
  let* id = Field.required_string_field json "pat_id" in
  let* pat_id = Result.map_error Authz_id.error_to_string (Authz_types.Pat_id.of_string id) in
  let* name = Field.required_nullable_string_field json "name" in
  let* label = Field.required_string_field json "status" in
  let* status = status_of_label label in
  let* issued_at_ms = Field.required_int_field json "issued_at_ms" in
  let* expires_at_ms = Field.required_nullable_int_field json "expires_at_ms" in
  let* last_used_at_ms = Field.required_nullable_int_field json "last_used_at_ms" in
  let* client = Field.required_nullable_string_field json "client" in
  Ok { pat_id; name; status; issued_at_ms; expires_at_ms; last_used_at_ms; client }
;;

let listing_of_json json =
  let* recorded_since_ms = Field.required_nullable_int_field json "recorded_since_ms" in
  let* rows = Field.required_list_field json "pats" in
  let* pats = Field.decode_list "pats" pat_of_json rows in
  Ok { recorded_since_ms; pats }
;;

(* ---- the PATs of the local operator ---- *)

type revocation =
  | Revoked_now
  | Revoked_before  (* By another run, or in the dashboard. *)

(* What a command asks for. The server of the workspace answers it, or this
   process does while no server runs. *)
type operator =
  { issue :
      name:Authz_name.t
      -> expires_at_ms:int option
      -> (Authz_credential_token.Pat.t, string) result
  ; listing : unit -> (listing, string) result
  ; revoke : Authz_types.Pat_id.t -> (revocation, string) result
  }

let answered ~action ~status body decode =
  if status <> 200
  then Error (Remote.refusal ~action ~status body)
  else
    (match Yojson.Safe.from_string body with
     | json -> decode json
     | exception Yojson.Json_error detail -> Error detail)
    |> Result.map_error (fun reason ->
      Printf.sprintf "the server was asked %s and its answer was not understood: %s" action reason)
;;

let issued_pat json =
  let* raw = Field.required_string_field json "token" in
  match Authz_credential_token.read (String.trim raw) with
  | Authz_credential_token.Pat_token pat -> Ok pat
  | Authz_credential_token.Service_credential_token _
  | Authz_credential_token.Player_credential_token _
  | Authz_credential_token.Pat_malformed
  | Authz_credential_token.Service_credential_malformed
  | Authz_credential_token.Player_credential_malformed
  | Authz_credential_token.No_prefix -> Error "its token is not a PAT"
;;

(* One command sends several requests with one session, so the session is asked
   about once, here, and no request has to be sent again after a new sign-in. *)
let through_the_server ~clock listener =
  let* () = Masc_cli_login.check_ready ~clock listener in
  let* cookie = Owner.working_local_operator_session ~clock listener in
  let origin = Host_address.loopback_origin ~port:(Upgrade.listener_port listener) in
  let headers = Owner.session_headers ~origin cookie in
  let timeout_sec = Masc_http_client.default_request_timeout_sec in
  let url = origin ^ Login_pat_routes.path in
  let confirmed () =
    Upgrade.confirm listener |> Result.map_error (Upgrade.departure_sentence listener)
  in
  Ok
    { issue =
        (fun ~name ~expires_at_ms ->
          let body = Authz_local_operator.mcp_pat_issue_body ~name ~expires_at_ms in
          let* () = confirmed () in
          let* status, answer =
            Masc_http_client.post_sync ~clock ~timeout_sec ~url ~headers ~body ()
            |> Result.map_error (fun detail ->
              Printf.sprintf
                "the server's answer did not arrive, so whether the PAT was issued is unknown: %s. If it was, `masc auth pat list` shows it."
                detail)
          in
          answered ~action:"to issue the PAT" ~status answer issued_pat)
    ; listing =
        (fun () ->
          let* () = confirmed () in
          let* status, answer = Masc_http_client.get_sync ~clock ~timeout_sec ~url ~headers () in
          answered ~action:"to list the PATs" ~status answer listing_of_json)
    ; revoke =
        (fun pat_id ->
          let url = url ^ "/" ^ Authz_types.Pat_id.to_string pat_id in
          let* () = confirmed () in
          let* { Masc_http_client.status; headers = (_ : (string * string) list); body = answer } =
            Masc_http_client.request ~clock ~timeout_sec ~method_:`DELETE ~url ~headers ()
            |> Result.map_error Masc_http_client.failure_to_string
          in
          (* The two statuses are those of [Login_pat_routes.revoke]. *)
          match status with
          | 204 -> Ok Revoked_now
          | 409 -> Ok Revoked_before
          | status -> Error (Remote.refusal ~action:"to revoke the PAT" ~status answer))
    }
;;

(* The list is written as the route writes it and read back, so a command says
   the same with a server and without one. *)
let listing_in_the_zone zone state ~user_id =
  let now_ms = now_ms () in
  let* rows =
    Field.decode_list
      "pats"
      (fun pat ->
        Login_credential_answers.pat zone state ~now_ms pat
        |> Result.map (fun fields -> `Assoc fields)
        |> Result.map_error Authz_body.error_to_string)
      (Authz_pat_state.of_user state.Authz_state.pats user_id)
  in
  listing_of_json (`Assoc [ Login_credential_answers.recorded_since zone; "pats", `List rows ])
;;

let in_the_files ~store ~base_path use =
  Masc_cli_login.with_lease ~base_path (fun () ->
    Eio_main.run (fun _env ->
      Crypto_rng.ensure_default ();
      let* store_path = store ~base_path ~config_dir:(Env_config_core.masc_config_dir_opt ()) in
      let* zone =
        Result.map_error
          Authz_zone.open_error_to_string
          (Authz_zone.open_at_start
             ~changes:None
             ~now_ms
             ~log_path:(Authz_log.path_of_base_path ~base_path)
             ~store_path)
      in
      let state () =
        let* trusted = Result.map_error Authz_zone.uncertain_to_string (Authz_zone.read zone) in
        Ok (trusted :> Authz_zone.snapshot).Authz_zone.state
      in
      let* opened = state () in
      match
        Authz_principal_state.find_identity
          opened.Authz_state.principals
          Authz_external_identity.local_operator
      with
      | None ->
        Error
          (Printf.sprintf
             "this workspace has no host-local operator principal; issue and end PATs in Account → Tokens of the dashboard (%s), or use `masc auth service-credential issue`"
             Dashboard_link.(path Account))
      | Some user_id ->
        use
          { issue =
              (fun ~name ~expires_at_ms ->
                Result.map_error
                  Authz_write.error_to_string
                  (Authz_pat.issue
                     ~name
                     zone
                     ~user_id
                     ~draw:(fun () -> Random_id.hex ~bytes:16)
                     ~scope:Authz_local_operator.mcp_pat_scope
                     ~expires_at_ms))
          ; listing =
              (fun () ->
                (match Server_credential_use.restore ~base_path zone with
                 | Ok () -> ()
                 | Error detail ->
                   Printf.eprintf "When the PATs were last used was not read: %s\n%!" detail);
                let* state = state () in
                listing_in_the_zone zone state ~user_id)
          ; revoke =
              (fun pat_id ->
                Authz_pat.revoke zone ~user_id pat_id
                |> Result.map (fun () -> Revoked_now)
                |> Result.map_error Authz_write.error_to_string)
          }))
;;

(* [store] finds the external store of the zone when no server runs. *)
let with_operator ~store ~base_path ~port use =
  let root = (Host_config.host ()).base_path_lease_root in
  let* owner =
    Upgrade.owner_without_making root ~base_path ~port
    |> Result.map_error Server_startup_takeover.owner_capture_error_to_string
  in
  match owner with
  | Upgrade.Server_here listener ->
    Owner.with_http (fun _sw clock ->
      let* operator = through_the_server ~clock listener in
      use operator)
  | Upgrade.Unowned -> in_the_files ~store ~base_path use
  | (Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as other ->
    let lease_dir = Upgrade.lease_directory root ~base_path in
    Error (Upgrade.owner_sentence ~lease_dir ~base_path ~port other)
;;

(* ---- how a PAT is shown ---- *)

let shown = Masc.Tui_terminal_text.sanitize_terminal_text
let instant ms = Time_codec.rfc3339_of_unix (float_of_int ms /. 1000.)

let last_use ~recorded_since_ms pat =
  match pat.last_used_at_ms, recorded_since_ms with
  | Some at_ms, (Some (_ : int) | None) ->
    let by = Option.fold ~none:"" ~some:(fun client -> " by " ^ shown client) pat.client in
    Printf.sprintf "last used %s%s" (instant at_ms) by
  | None, Some since_ms -> "not used since " ^ instant since_ms
  | None, None -> "no use recorded yet"
;;

let revoke_command ~base_path ~port pat_id =
  Printf.sprintf
    "masc auth pat revoke %s --base-path %s --port %d"
    (Authz_types.Pat_id.to_string pat_id)
    (Filename.quote base_path)
    port
;;

(* ---- masc mcp-config ---- *)

let is_valid_env_var name =
  let len = String.length name in
  len > 0
  &&
  match name.[0] with
  | 'A' .. 'Z' | 'a' .. 'z' | '_' ->
    let rec loop i =
      if i >= len
      then true
      else (
        match name.[i] with
        | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' -> loop (i + 1)
        | _ -> false)
    in
    loop 1
  | _ -> false
;;

(* How long a PAT of [mcp_config] works when no flag names a lifetime. *)
let default_pat_lifetime_days = 90

let resolve_pat_expiry_ms ~expiring ~expiry_hours ~no_expiry =
  let hour_ms = 3600 * 1000 in
  let after hours = Ok (Some (now_ms () + (hours * hour_ms))) in
  let more_than_one flags =
    Error (String.concat " and " flags ^ " name different lifetimes; pass one")
  in
  match expiring, expiry_hours, no_expiry with
  | false, None, false -> after (24 * default_pat_lifetime_days)
  | true, None, false -> after 24
  | false, Some hours, false ->
    if hours < 1 || hours > 8760
    then Error "--expiry-hours must be between 1 and 8760"
    else after hours
  | false, None, true -> Ok None
  | true, Some (_ : int), false -> more_than_one [ "--expiring"; "--expiry-hours" ]
  | true, None, true -> more_than_one [ "--expiring"; "--no-expiry" ]
  | false, Some (_ : int), true -> more_than_one [ "--expiry-hours"; "--no-expiry" ]
  | true, Some (_ : int), true -> more_than_one [ "--expiring"; "--expiry-hours"; "--no-expiry" ]
;;

let print_client_config ~host ~port ~client_env ~pat mcp_client =
  let advertised_host = Host_address.normalize_advertised_host host in
  let dashboard_url =
    Uri.make ~scheme:"http" ~host:advertised_host ~port ~path:"/" () |> Uri.to_string
  in
  let mcp_url =
    Uri.make ~scheme:"http" ~host:advertised_host ~port ~path:"/mcp" () |> Uri.to_string
  in
  let rendered =
    Authz_local_operator.render_mcp_client_config
      ~dashboard_url
      ~mcp_url
      ~token_env_var:client_env
      ~token:pat
      mcp_client
  in
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  match
    print_endline rendered;
    flush stdout
  with
  | () -> Ok ()
  | exception Sys_error detail -> Error detail
;;

(* The config is printed by now and its PAT works, so what goes wrong here is
   said and takes nothing back. The command fails only when it was asked to
   replace the earlier PATs and did not. [before] is the list as it was before
   the new PAT was issued. *)
let see_to_earlier_pats operator ~before ~base_path ~port ~name ~replace =
  match before with
  | Error reason ->
    Printf.eprintf
      "mcp-config: the config printed is good, but the PATs issued before were not read: %s\n%!"
      reason;
    if replace then 1 else 0
  | Ok { recorded_since_ms; pats } ->
    let name = Authz_name.to_string name in
    let earlier =
      List.filter
        (fun pat ->
          (match pat.status with
           | Open -> true
           | Expired | Revoked | Revocation_pending | Unknown -> false)
          && Option.equal String.equal pat.name (Some name))
        pats
    in
    List.fold_left
      (fun code pat ->
        let id = Authz_types.Pat_id.to_string pat.pat_id in
        if not replace
        then (
          Printf.eprintf
            "mcp-config: PAT %s, issued before as \"%s\", is still open, %s. End it with `%s`, or pass --replace next time.\n%!"
            id
            (shown name)
            (last_use ~recorded_since_ms pat)
            (revoke_command ~base_path ~port pat.pat_id);
          code)
        else (
          match operator.revoke pat.pat_id with
          | Ok (Revoked_now | Revoked_before) ->
            Printf.eprintf
              "mcp-config: PAT %s, issued before as \"%s\", is revoked.\n%!"
              id
              (shown name);
            code
          | Error reason ->
            Printf.eprintf
              "mcp-config: the config printed is good, but PAT %s could not be ended. Try again with `%s`. %s\n%!"
              id
              (revoke_command ~base_path ~port pat.pat_id)
              reason;
            1))
      0
      earlier
;;

let bootstrapped_store ~base_path ~config_dir =
  let* ensured = Masc_cli_login.ensure_bootstrapped_multi_account ~base_path ~config_dir in
  match ensured with
  | `Bootstrapped booted | `Existing booted ->
    Ok (Authz_boot_mode_read.multi_account_external_store booted)
;;

(** [mcp_config ~client] issues a non-admin PAT
    ({!Authz_local_operator.mcp_pat_scope}), saves it at mode [0600] in
    [<base_path>/.masc/auth/local-operator.pat], and prints the client
    configuration block of [client] ([env], [codex] or [claude-desktop]), which
    holds the token. Standard output has nothing else.

    The PAT is called [name], or [mcp-config <client>] without one. It works
    for [default_pat_lifetime_days], unless one of [expiring] (24 hours),
    [expiry_hours] and [no_expiry] says otherwise; two of them are refused. A
    wrong name or lifetime is refused before anything is asked or opened.

    The open PATs that were issued before under the same name are listed on
    standard error, each with its last use and the command that ends it. With
    [replace] they are revoked instead, once the new one is saved and printed.
    They are looked up before the new one is issued, so two runs at once do not
    revoke each other's.

    Returns [0] on success, [2] for an unknown [client], and [1] on a refusal.
    It is [1] too when [replace] left an earlier PAT open; the configuration
    that was printed is good then, and the message says so. *)
let mcp_config
      ~base_path
      ~host
      ~port
      ~client_env
      ~name
      ~expiring
      ~expiry_hours
      ~no_expiry
      ~replace
      ~client
  =
  match Authz_local_operator.mcp_client_of_string client with
  | None ->
    Printf.eprintf "mcp-config: unknown client %S (use env, codex, or claude-desktop)\n%!" client;
    2
  | Some mcp_client ->
    let result =
      let* () =
        if is_valid_env_var client_env
        then Ok ()
        else
          Error
            (Printf.sprintf
               "--client-env %S must be a valid POSIX environment variable name ([A-Za-z_][A-Za-z0-9_]*)"
               client_env)
      in
      let* name =
        match name with
        | None -> Ok (Authz_local_operator.mcp_pat_name mcp_client)
        | Some name ->
          Authz_name.of_string name
          |> Result.map_error (fun error -> "--name: " ^ Authz_name.error_to_string error)
      in
      let* expires_at_ms = resolve_pat_expiry_ms ~expiring ~expiry_hours ~no_expiry in
      with_operator ~store:bootstrapped_store ~base_path ~port (fun operator ->
        (* Read before the PAT is issued, and used after it is printed. Of two
           terminals that run this at once, at most one then finds the new PAT
           of the other, so with [replace] they never end each other's. *)
        let before = operator.listing () in
        let* pat = operator.issue ~name ~expires_at_ms in
        let issued = Authz_credential_token.Pat.id pat in
        (* The PAT works from here on, so a failure says which one it leaves. *)
        let left_open reason =
          Printf.sprintf
            "%s. The PAT %s was issued and is open; if you do not use it, end it with `%s`."
            reason
            (Authz_types.Pat_id.to_string issued)
            (revoke_command ~base_path ~port issued)
        in
        let* pat_file =
          Authz_local_operator.write_pat ~base_path pat
          |> Result.map_error (fun error ->
            left_open (Authz_local_operator.write_error_to_string error))
        in
        let* () =
          print_client_config ~host ~port ~client_env ~pat mcp_client
          |> Result.map_error (fun detail ->
            left_open
              (Printf.sprintf "the PAT is saved in %s, but stdout failed: %s" pat_file detail))
        in
        Ok (see_to_earlier_pats operator ~before ~base_path ~port ~name ~replace))
    in
    (match result with
     | Ok code -> code
     | Error message ->
       Printf.eprintf "mcp-config failed: %s\n%!" message;
       1)
;;

(* ---- masc auth pat ---- *)

let refused command reason =
  Printf.eprintf "masc auth pat %s: %s\n%!" command reason;
  1
;;

(* These commands set no workspace up: one that was never activated is refused. *)
let with_activated_operator ~base_path ~port use =
  with_operator
    ~store:(fun ~base_path ~config_dir ->
      Authz_activation.active_store ~base_path ~config_dir
      |> Result.map_error Authz_activation.invite_error_to_string)
    ~base_path
    ~port
    use
;;

(** [masc auth pat list]: every PAT of the operator, the ended ones too, one
    line each with tabs between its id, name, status, the time it was issued,
    its expiry, its last use and the program that used it. No token and no
    digest is printed. *)
let list ~base_path ~port =
  match with_activated_operator ~base_path ~port (fun operator -> operator.listing ()) with
  | Error reason -> refused "list" reason
  | Ok { recorded_since_ms = (_ : int option); pats = [] } ->
    print_endline "No PAT is issued.";
    0
  | Ok { recorded_since_ms; pats } ->
    List.iter
      (fun pat ->
        Printf.printf
          "%s\t%s\t%s\t%s\t%s\t%s\t%s\n"
          (Authz_types.Pat_id.to_string pat.pat_id)
          (Option.fold ~none:"-" ~some:shown pat.name)
          (status_label pat.status)
          (instant pat.issued_at_ms)
          (Option.fold ~none:"never" ~some:instant pat.expires_at_ms)
          (Option.fold ~none:"-" ~some:instant pat.last_used_at_ms)
          (Option.fold ~none:"-" ~some:shown pat.client))
      pats;
    flush stdout;
    if List.exists (fun pat -> Option.is_none pat.last_used_at_ms) pats
    then
      prerr_endline
        (match recorded_since_ms with
         | Some since_ms ->
           Printf.sprintf
             "A last use of - means not used since %s: uses are recorded from then on."
             (instant since_ms)
         | None -> "A last use of - means nothing yet: no server has recorded uses.");
    0
;;

(** [masc auth pat revoke]: ends the PAT [pat_id]. The operator is an Admin, so
    it can be the PAT of another person. *)
let revoke ~base_path ~port ~pat_id =
  match
    let* id =
      Authz_types.Pat_id.of_string pat_id
      |> Result.map_error (fun error -> "PAT_ID is not an id: " ^ Authz_id.error_to_string error)
    in
    with_activated_operator ~base_path ~port (fun operator -> operator.revoke id)
  with
  | Error reason -> refused "revoke" reason
  | Ok Revoked_before -> refused "revoke" (Printf.sprintf "the PAT %s was revoked before" pat_id)
  | Ok Revoked_now ->
    Printf.printf "The PAT %s is revoked.\n" pat_id;
    0
;;

(* ---- the command line ---- *)

open Cmdliner

(* One-touch "connect your MCP client": issues a Multi-Account scoped PAT for
   the workspace's local operator (online via POST /api/v1/auth/pats when the
   server runs, or offline via Authz_pat.issue under the BasePath lease when
   stopped), persists it at 0600 in .masc/auth/local-operator.pat, wraps it in
   a ready client-config block, and tells of the PATs of the same name that are
   still open. *)
let mcp_config_client_env =
  let doc =
    "POSIX env var name your MCP client reads to pick up the issued scoped \
     PAT. Rendered into the emitted config."
  in
  Arg.(value & opt string Env_config_core.client_token_env_key
       & info ["client-env"] ~docv:"VAR" ~doc)

let mcp_config_name =
  let doc =
    "What the PAT is called in the lists of PATs, so it can be told from the \
     others. Without it, mcp-config and the word given to --client."
  in
  Arg.(value & opt (some string) None & info ["name"] ~docv:"NAME" ~doc)

let mcp_config_expiring =
  let doc =
    "Issue a scoped PAT that expires in 24 hours. Cannot be combined with \
     --expiry-hours or --no-expiry."
  in
  Arg.(value & flag & info ["expiring"] ~doc)

let mcp_config_expiry_hours =
  let doc =
    "Issue a scoped PAT that expires this many hours from now. Accepts \
     1..8760; cannot be combined with --expiring or --no-expiry."
  in
  Arg.(value & opt (some int) None & info ["expiry-hours"] ~docv:"HOURS" ~doc)

let mcp_config_no_expiry =
  let doc =
    "Issue a scoped PAT that never expires and works until it is revoked. \
     Cannot be combined with --expiring or --expiry-hours."
  in
  Arg.(value & flag & info ["no-expiry"] ~doc)

let mcp_config_replace =
  let doc =
    "Once the new PAT is saved, revoke the open PATs that were issued before \
     under the same name. Every client that still sends one of them has to get \
     the new PAT."
  in
  Arg.(value & flag & info ["replace"] ~doc)

let mcp_config_client =
  let doc =
    "Which config block to emit: env (shell exports, any bearer-env client), \
     codex (bearer-env TOML), or claude-desktop (mcp-remote JSON)."
  in
  Arg.(value & opt string "env" & info ["client"] ~docv:"CLIENT" ~doc)

let mcp_config_cmd =
  let doc =
    "Issue a Multi-Account scoped PAT and print a ready MCP client config so \
     a client can connect without hand-wiring the URL, token, and header."
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        (Printf.sprintf
           "Issues a personal access token (PAT) of the host-local operator, \
            saves it in .masc/auth/local-operator.pat and prints the config on \
            standard output. The PAT expires after %d days; --expiring, \
            --expiry-hours and --no-expiry change that."
           default_pat_lifetime_days)
    ; `P
        "Each run issues another PAT and leaves the earlier ones open. The open \
         ones of the same name are listed on standard error, each with its last \
         use and the command that ends it; --replace ends them. masc auth pat \
         list shows every PAT."
    ]
  in
  let info = Cmd.info "mcp-config" ~doc ~man in
  let run base_path host port client_env name expiring expiry_hours no_expiry
      replace client =
    mcp_config
      ~base_path ~host ~port ~client_env ~name ~expiring ~expiry_hours
      ~no_expiry ~replace ~client
  in
  Cmd.v info
    Term.(
      const run $ Masc_cli_workspace.base_path $ Masc_cli_workspace.host
      $ Masc_cli_workspace.port $ mcp_config_client_env $ mcp_config_name
      $ mcp_config_expiring $ mcp_config_expiry_hours $ mcp_config_no_expiry
      $ mcp_config_replace $ mcp_config_client)

let cmd =
  let where_note =
    `P
      "While a server runs on the workspace the command asks it, as the \
       host-local operator. With none it takes the workspace lease and opens \
       the authorization files itself; a workspace that was never activated \
       is refused."
  in
  let list_cmd =
    let doc = "List the PATs of the host-local operator, with no token." in
    let man =
      [ `S Manpage.s_description
      ; `P
          "Prints one line for each PAT, the ended ones too, with these \
           columns between tabs: id, name (- when it has none), status, \
           issued, expires (or never), last use (or -), and the program that \
           used it last."
      ; where_note
      ]
    in
    Cmd.v
      (Cmd.info "list" ~doc ~man)
      Term.(
        const (fun base_path port -> list ~base_path ~port)
        $ Masc_cli_workspace.base_path
        $ Masc_cli_workspace.port)
  in
  let revoke_cmd =
    let pat_id =
      let doc = "The id of the PAT, as masc auth pat list prints it." in
      Arg.(required & pos 0 (some string) None & info [] ~docv:"PAT_ID" ~doc)
    in
    let doc = "Revoke a PAT. The client that sends it stops working at once." in
    let man =
      [ `S Manpage.s_description
      ; `P
          "The host-local operator is an Admin, so the id of a PAT of another \
           person is taken too."
      ; where_note
      ]
    in
    Cmd.v
      (Cmd.info "revoke" ~doc ~man)
      Term.(
        const (fun base_path port pat_id -> revoke ~base_path ~port ~pat_id)
        $ Masc_cli_workspace.base_path
        $ Masc_cli_workspace.port
        $ pat_id)
  in
  let doc =
    "List and revoke the personal access tokens (PATs) of the host-local \
     operator, which masc mcp-config issues."
  in
  Cmd.group (Cmd.info "pat" ~doc) [ list_cmd; revoke_cmd ]
