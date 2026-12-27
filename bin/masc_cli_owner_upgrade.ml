module Upgrade = Server_upgrade_preparation

(* What the port a server announces said to one [GET /health]. *)
type compact_answer =
  | Answers of string option  (* A 200, and the version it names when one is read. *)
  | No_answer

type observation =
  | Free
  | Unknown_server
  | Same_workspace of { pid : int; health : compact_answer }
  | Same_workspace_on_another_port of { pid : int; port : int }
  | Owner_unannounced of { pid : int }

let error_message = function
  | Upgrade.Sign_in_failed ->
    "This MASC got no local operator credential to send: signing in to the workspace failed \
     (its reason is printed above), or the credential it wrote could not be read back. No \
     credential was sent to the running server."
  | Admin_required ->
    "The running server refused (401 or 403) the operator credential that this MASC had just \
     checked or written for the workspace. This MASC accepts that credential and the server \
     does not; signing in again does not change this."
  | Server_starting ->
    "The running workspace is still starting. Try again once it is ready; signing in does not change this."
  | Admin_check_unanswered ->
    "The running workspace did not answer the local operator access check. Try again."
  | Incumbent_changed ->
    "The server that announces this port changed after inspection. Refresh setup before restarting it."
  | Not_confirmed { listener; departure } ->
    (* The pid and the cause of the departure, not only that something
       changed. The sign-in may have happened by then; the stop has not. *)
    Upgrade.departure_sentence listener departure ^ " It was not asked to stop."
  | Owner_unavailable -> "The running workspace owner could not be verified."
  | Invalid_health -> "The server of this workspace did not answer its version on the selected port."
  | Already_requested -> "A graceful shutdown was already requested."
  | Closed -> "This server inspection is no longer active. Refresh setup."
  | Port_unavailable -> "The selected port could not be inspected."

let emit json = print_endline (Yojson.Safe.to_string json)

let with_http f =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      Eio_context.set_env env;
      Eio_context.set_switch sw;
      Eio_context.set_net (Eio.Stdenv.net env);
      Eio_context.set_clock (Eio.Stdenv.clock env);
      Masc_http_client.with_scoped_pool ~sw ~env (fun () -> f sw (Eio.Stdenv.clock env))))

let is_loopback_origin origin =
  let uri = Uri.of_string origin in
  Option.equal String.equal (Uri.scheme uri) (Some "http")
  && Option.is_none (Uri.userinfo uri)
  && Host_address.is_loopback_host_opt (Uri.host uri)
  && (let path = Uri.path uri in String.equal path "" || String.equal path "/")
  && Uri.query uri = []
  && Option.is_none (Uri.fragment uri)

let session_cookie_header cookie =
  "cookie", Authz_browser_request.session_cookie ^ "=" ^ Authz_browser_session.Cookie.to_value cookie

let session_headers ~origin cookie =
  [ session_cookie_header cookie
  ; "origin", origin
  ; Authz_browser_request.csrf_header, Authz_browser_session.csrf_token cookie
  ; "content-type", "application/json"
  ]

let session_cookie_of_set_cookie_headers headers =
  let prefix = Authz_browser_request.session_cookie ^ "=" in
  let prefix_len = String.length prefix in
  List.find_map
    (fun (name, value) ->
       if not (String.equal (String.lowercase_ascii (String.trim name)) "set-cookie")
       then None
       else
         let pair =
           match String.index_opt value ';' with
           | Some idx -> String.sub value 0 idx
           | None -> value
         in
         let pair = String.trim pair in
         if String.starts_with ~prefix pair
         then
           Authz_browser_session.Cookie.of_value
             (String.sub pair prefix_len (String.length pair - prefix_len))
         else None)
    headers

let exchange_local_operator_session ~clock ~origin ~base_path =
  if not (is_loopback_origin origin)
  then Error "local-operator sign-in is restricted to loopback HTTP origins"
  else
    let open Result.Syntax in
    let* key =
      Authz_local_operator.read_key ~base_path
      |> Result.map_error (fun error ->
        let reason = Authz_local_operator.verify_error_to_string error in
        match error with
        | Authz_local_operator.Key_absent ->
          Printf.sprintf
            "%s; masc auth rotate-local-key writes one, or sign in through the dashboard at %s%s"
            reason
            origin
            Dashboard_link.(path Account)
        | Authz_local_operator.Key_unreadable (_ : string) | Authz_local_operator.Key_mismatch -> reason)
    in
    let* response =
      Masc_http_client.post_response_sync
        ~clock
        ~timeout_sec:Masc_http_client.default_request_timeout_sec
        ~url:(origin ^ Login_routes.local_login_path)
        ~headers:[ "content-type", "application/json"; "origin", origin ]
        ~body:(Yojson.Safe.to_string (`Assoc [ "key", `String key ]))
        ()
    in
    if response.status <> 200
    then
      Error
        (match Masc.Refusal_sentence.of_body response.body with
         | Some said ->
           Printf.sprintf "local-operator sign-in failed (HTTP %d): %s" response.status said
         | None -> Printf.sprintf "local-operator sign-in failed (HTTP %d)" response.status)
    else
      match session_cookie_of_set_cookie_headers response.headers with
      | None -> Error "local-operator sign-in response omitted a valid session cookie"
      | Some cookie ->
        let* (_ : string) =
          Authz_local_operator.write_session ~base_path cookie
          |> Result.map_error Authz_local_operator.write_error_to_string
        in
        Ok cookie

let refresh_local_operator_session = exchange_local_operator_session

let ensure_local_operator_session ~clock ~origin ~base_path =
  if not (is_loopback_origin origin)
  then Error "local-operator session credentials are restricted to loopback HTTP origins"
  else
    match Authz_local_operator.read_session ~base_path with
    | Ok cookie -> Ok cookie
    | Error _ -> exchange_local_operator_session ~clock ~origin ~base_path

let port_free port =
  try
    let socket = Unix.socket ~cloexec:true Unix.PF_INET Unix.SOCK_STREAM 0 in
    Fun.protect ~finally:(fun () -> Unix.close socket) (fun () ->
      Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, port));
      true)
  with Unix.Unix_error _ -> false

(* What the kernel shows of the process that holds a workspace, read without
   making anything ([Upgrade.owner_without_making]). *)
let owner ~base_path ~port =
  Upgrade.owner_without_making (Host_config.host ()).base_path_lease_root ~base_path ~port
  |> Result.map_error Server_startup_takeover.owner_capture_error_to_string

let owner_unread ~base_path reason =
  Printf.sprintf "The owner of %s could not be checked (%s). No server was changed." base_path reason

let confirmed_listener ~base_path ~port =
  let root = (Host_config.host ()).base_path_lease_root in
  match Upgrade.owner_without_making root ~base_path ~port with
  | Error unread ->
    Error
      (Printf.sprintf
         "The owner of %s could not be checked (%s). Nothing was sent."
         base_path
         (Server_startup_takeover.owner_capture_error_to_string unread))
  | Ok (Upgrade.Server_here listener) ->
    (match Upgrade.confirm listener with
     | Ok () -> Ok listener
     | Error departure -> Error (Upgrade.departure_sentence listener departure ^ " Nothing was sent."))
  | Ok ((Upgrade.Unowned | Upgrade.Server_elsewhere _ | Upgrade.Owner_unannounced _) as other) ->
    Error
      (Upgrade.owner_sentence ~lease_dir:(Upgrade.lease_directory root ~base_path) ~base_path ~port other
       ^ " Nothing was sent.")

let listener_origin listener = Host_address.loopback_origin ~port:(Upgrade.listener_port listener)

let confirmed_origin ~base_path ~port =
  Result.map listener_origin (confirmed_listener ~base_path ~port)

let whoami_path = "/api/v1/auth/whoami"

(* Each trade of the key is one more session that lives for seven days, so the
   stored one is asked about first. Only a 401 says that it ended. A server
   that is not ready answers something else, which says nothing about it. *)
let working_local_operator_session ~clock listener =
  let open Result.Syntax in
  let base_path = Upgrade.listener_base_path listener in
  let origin = listener_origin listener in
  let confirmed () =
    Upgrade.confirm listener |> Result.map_error (Upgrade.departure_sentence listener)
  in
  let sign_in () =
    let* () = confirmed () in
    exchange_local_operator_session ~clock ~origin ~base_path
  in
  let not_said why =
    Error
      (Printf.sprintf
         "the server did not say whether the stored local operator session still works (%s), \
          so no new one was made. Try again once the server is ready."
         why)
  in
  match Authz_local_operator.read_session ~base_path with
  | Error
      ( Authz_local_operator.Session_absent
      | Authz_local_operator.Session_unreadable (_ : string)
      | Authz_local_operator.Session_malformed ) -> sign_in ()
  | Ok cookie ->
    let* () = confirmed () in
    (match
       Masc_http_client.get_sync
         ~clock
         ~timeout_sec:Masc_http_client.default_request_timeout_sec
         ~url:(origin ^ whoami_path)
         ~headers:[ session_cookie_header cookie ]
         ()
     with
     | Ok (200, (_ : string)) -> Ok cookie
     | Ok (401, (_ : string)) -> sign_in ()
     | Ok (status, (_ : string)) -> not_said (Printf.sprintf "HTTP %d" status)
     | Error detail -> not_said detail)

let ensure_local_operator_login ~clock ~base_path ~port =
  match
    Result.bind (confirmed_listener ~base_path ~port) (working_local_operator_session ~clock)
  with
  | Ok (_ : Authz_browser_session.Cookie.t) ->
    prerr_endline "Local operator credential ready.";
    0
  | Error message ->
    prerr_endline message;
    1

(* The kernel names the server and the port it announces. The answer of that
   port only says whether it serves and which version, read without
   credentials inside a window, since a stopped server accepts and says
   nothing. *)
let compact_answer ~clock ~port ~decode =
  match Masc_http_client.get_sync ~clock
    ~timeout_sec:Masc_http_client.default_request_timeout_sec ~headers:[]
    ~url:(Host_address.loopback_origin ~port ^ Server_health_paths.health) () with
  | Ok (200, body) -> Answers (decode body)
  | Ok _ | Error _ -> No_answer

(* The status the installer offers a stop on. Only the
   server the kernel names as lease owner and announcer of [port] is
   [same_workspace]; whatever answers on a port that no owner announces is
   [unknown_server]. An owner that cannot be read gives no status. *)
let inspect ~base_path ~port =
  match Authz_boot_mode_read.check_config ~base_path with
  | Error refusal ->
    emit (`Assoc ["schema", `String "masc.setup_server_unread.v1"; "read_only", `Bool true;
      "error", `String (Authz_boot_mode_read.refused_line ~base_path refusal
                        ^ ". No server was changed.")]);
    1
  | Ok () ->
  let observed = with_http (fun _ clock ->
    match owner ~base_path ~port with
    | Error reason -> Error reason
    | Ok Upgrade.Unowned -> Ok (if port_free port then Free else Unknown_server)
    | Ok (Upgrade.Server_here listener) ->
      Ok (Same_workspace { pid = Upgrade.listener_pid listener;
        health = compact_answer ~clock ~port ~decode:Upgrade.compact_health_version })
    | Ok (Upgrade.Server_elsewhere { pid; port = announced }) ->
      Ok (Same_workspace_on_another_port { pid; port = announced })
    | Ok (Upgrade.Owner_unannounced { pid }) -> Ok (Owner_unannounced { pid })) in
  match observed with
  | Error reason ->
    emit (`Assoc ["schema", `String "masc.setup_server_unread.v1"; "read_only", `Bool true;
      "error", `String (owner_unread ~base_path reason)]);
    1
  | Ok observed ->
  let answers = function
    | Answers (Some version) -> ["server_answers", `Bool true; "server_version", `String version]
    | Answers None -> ["server_answers", `Bool true]
    | No_answer -> ["server_answers", `Bool false] in
  let fields = match observed with
    | Free -> ["status", `String "free"]
    | Unknown_server -> ["status", `String "unknown_server"]
    | Same_workspace { pid; health } ->
      ["status", `String "same_workspace"; "server_pid", `Int pid] @ answers health
    | Same_workspace_on_another_port { pid; port } ->
      ["status", `String "same_workspace_on_another_port"; "server_pid", `Int pid; "server_port", `Int port]
    | Owner_unannounced { pid } -> ["status", `String "owner_unannounced"; "server_pid", `Int pid] in
  let alternative = match observed with
    | Free | Same_workspace _ | Same_workspace_on_another_port _ | Owner_unannounced _ -> []
    | Unknown_server ->
      (match Upgrade.suggest_loopback_port () with Ok port -> ["suggested_port", `Int port] | Error _ -> []) in
  emit (`Assoc (["schema", `String "masc.setup_server.v1"; "read_only", `Bool true;
    "installed_version", `String Build_version.current] @ fields @ alternative)); 0

(* Signs the local operator in and hands its session cookie to
   [Upgrade.prepare] (#51321). The session is read/minted only after the
   kernel names [listener] again and its port answers [expected_version]
   ([Upgrade.authorize_initial]), and the cookie goes only to [listener]
   ([Upgrade.prepare] and [Upgrade.request_termination] ask the kernel again
   before each send). *)
let with_selected_owner ~sw ~clock ~listener ~expected_version ~login use =
  let open Result.Syntax in
  let* () = Upgrade.authorize_initial ~clock listener ~expected_version ~login:(fun () -> login () = 0) in
  let base_path = Upgrade.listener_base_path listener in
  let* cookie =
    match Authz_local_operator.read_session ~base_path with
    | Error _ -> Error Upgrade.Sign_in_failed
    | Ok cookie -> Ok cookie
  in
  let* owner = Upgrade.prepare ~sw ~clock ~listener ~cookie in
  Fun.protect ~finally:(fun () -> Upgrade.close owner) (fun () -> use owner)

type request_phase = Request_not_confirmed | Request_confirmed

type stop_refusal =
  | Owner_unverified
  | Owner_not_stopped of { pid : int; error : Upgrade.error }
  | Owner_unread of { base_path : string; reason : string }
  | Not_the_server_to_stop of { base_path : string; port : int; owner : Upgrade.owner }

let refusal_code = function
  | Owner_not_stopped { pid = (_ : int); error = Upgrade.Admin_required } -> "credential_refused"
  | Owner_not_stopped
      { pid = (_ : int);
        error =
          ( Upgrade.Invalid_health | Sign_in_failed | Server_starting | Admin_check_unanswered
          | Owner_unavailable | Incumbent_changed
          | Not_confirmed
              { listener = (_ : Upgrade.server_listener); departure = (_ : Upgrade.departure) }
          | Already_requested | Closed | Port_unavailable ) }
  | Owner_unverified | Owner_unread { base_path = (_ : string); reason = (_ : string) }
  | Not_the_server_to_stop
      { base_path = (_ : string); port = (_ : int); owner = (_ : Upgrade.owner) } ->
    "precondition_unmet"

let stop_refusal_message = function
  | Owner_unverified -> error_message Upgrade.Owner_unavailable
  | Owner_not_stopped { pid; error = Upgrade.Admin_required } ->
    Printf.sprintf "%s No server was stopped. To replace it, stop pid %d yourself (send it \
                    SIGTERM and wait for it to exit), then run masc setup again."
      (error_message Upgrade.Admin_required) pid
  | Owner_not_stopped
      { pid = (_ : int);
        error =
          ( Upgrade.Invalid_health | Sign_in_failed | Server_starting | Admin_check_unanswered
          | Owner_unavailable | Incumbent_changed
          | Not_confirmed
              { listener = (_ : Upgrade.server_listener); departure = (_ : Upgrade.departure) }
          | Already_requested | Closed | Port_unavailable ) as error } -> error_message error
  | Owner_unread { base_path; reason } -> owner_unread ~base_path reason
  | Not_the_server_to_stop { base_path; port; owner } ->
    Upgrade.owner_sentence
      ~lease_dir:(Upgrade.lease_directory (Host_config.host ()).base_path_lease_root ~base_path)
      ~base_path ~port owner
    ^ " No server was signed in to or stopped."

let owner_lease_run_dir ~base_path =
  Server_startup_takeover.lease_run_dir (Host_config.host ()).base_path_lease_root ~base_path
  |> Result.map_error (fun (_ : Server_startup_takeover.base_path_lock_rejection) ->
    Owner_unverified)

let stoppable ~base_path ~port =
  match owner ~base_path ~port with
  | Error reason -> Error (Owner_unread { base_path; reason })
  | Ok (Upgrade.Server_here listener) -> Ok listener
  | Ok
      (( Upgrade.Unowned
       | Upgrade.Owner_unannounced { pid = (_ : int) }
       | Upgrade.Server_elsewhere { pid = (_ : int); port = (_ : int) } ) as owner) ->
    Error (Not_the_server_to_stop { base_path; port; owner })

let stop ~base_path ~port ~expected_version =
  let phase = ref Request_not_confirmed in
  let result = try
    with_http (fun sw clock ->
      let open Result.Syntax in
      let* listener = stoppable ~base_path ~port in
      let pid = Upgrade.listener_pid listener in
      let not_stopped answer = Result.map_error (fun error -> Owner_not_stopped { pid; error }) answer in
      let* run_dir = owner_lease_run_dir ~base_path in
      let login () = ensure_local_operator_login ~clock ~base_path ~port in
      not_stopped @@
      with_selected_owner ~sw ~clock ~listener ~expected_version ~login (fun owner ->
        match Upgrade.request_termination_and_observe owner ~observe:(fun () ->
          phase := Request_confirmed;
          prerr_endline "Waiting for this workspace to shut down gracefully. Ctrl-C stops waiting; setup never forces it down.";
          let rec wait attempts =
            let* state = Upgrade.replacement_readiness ~run_dir ~base_path ~port in
            match state with
            | Owner_draining when attempts > 0 ->
              Eio.Time.sleep clock 0.2; wait (attempts - 1)
            | Port_busy when attempts > 0 ->
              Eio.Time.sleep clock 0.2; wait (attempts - 1)
            | (Owner_draining | Port_busy | Replacement_can_start) as state -> Ok state in
          wait 25) with
        | Not_requested error -> Error error
        | Requested observation -> Ok observation))
    with Unix.Unix_error _ | Sys_error _ ->
      (match !phase with
       | Request_not_confirmed -> Error Owner_unverified
       | Request_confirmed -> Ok (Error Upgrade.Owner_unavailable)) in
  match result with
  | Error refusal -> emit (`Assoc ["schema", `String "masc.setup_server_error.v1";
    "termination_requested", `Bool false; "refusal", `String (refusal_code refusal);
    "error", `String (stop_refusal_message refusal)]); 1
  | Ok observation ->
    let readiness, detail = match observation with
      | Ok Upgrade.Owner_draining -> "owner_draining", []
      | Ok Port_busy -> "port_busy", []
      | Ok Replacement_can_start -> "replacement_can_start", []
      | Error error -> "observation_failed", ["observation_error", `String (error_message error)] in
    emit (`Assoc (["schema", `String "masc.setup_server_shutdown.v1";
      "termination_requested", `Bool true; "readiness", `String readiness] @ detail)); 0
