open Result.Syntax

type sandbox_logs_reader =
  config:Workspace.config ->
  keeper_name:string ->
  timeout_sec:float ->
  tail:int ->
  (Yojson.Safe.t, Keeper_sandbox_control.sandbox_logs_error) result

let sandbox_logs_reader_ref : sandbox_logs_reader option Atomic.t =
  Atomic.make None

let require_sandbox_logs_access (auth : Graphql_keeper_read_access.authorized) keeper :
    (unit, Gql_field_error.t) result =
  let* state =
    match auth.Graphql_keeper_read_access.authz_state with
    | Some s -> Ok s
    | None ->
        Error
          (Gql_field_error.Failed
             "Keeper authorization state is not configured")
  in
  if
    not
      (Keeper_access.check ~state ~caller:(Keeper_access.Caller auth.Graphql_keeper_read_access.caller)
         ~scope:Keeper_access_scope.Sandbox_or_stop ~keeper)
  then
    Error
      (Gql_field_error.Forbidden "caller is not authorized for this Keeper")
  else if not (Keeper_access.pat_allows_keeper_mutation auth.Graphql_keeper_read_access.caller) then
    Error
      (Gql_field_error.Forbidden
         (Auth_gate.reason_to_string Auth_gate.Pat_scope_lacks_own_keeper))
  else Ok ()

(* ========================================================================= *)
(* 2. Query.keeperSandboxLogs (/api/v1/gate/keeper-sandbox-logs)             *)
(* ========================================================================= *)

type sandbox_logs_state =
  | Sls_available
  | Sls_no_instance
  | Sls_no_local_stream

type sandbox_kata_alignment =
  | Ska_selectors_match
  | Ska_selectors_differ
  | Ska_selectors_unavailable

type sandbox_log_instance =
  { sli_instance_id : string
  ; sli_instance_name : string
  ; sli_running : bool option
  ; sli_stdout : string
  ; sli_stderr : string
  ; sli_error : string option
  }

type sandbox_logs_snapshot =
  { sl_keeper : string
  ; sl_backend : string option
  ; sl_state : sandbox_logs_state
  ; sl_reason : string option
  ; sl_reason_code : string option
  ; sl_kata_alignment : sandbox_kata_alignment option
  ; sl_tail : int
  ; sl_instances : sandbox_log_instance list
  }

type sandbox_logs_failure =
  { slf_keeper : string
  ; slf_message : string
  }

type sandbox_logs_result =
  | Slr_snapshot of sandbox_logs_snapshot
  | Slr_not_found of sandbox_logs_failure
  | Slr_meta_read_failed of sandbox_logs_failure
  | Slr_backend_failed of sandbox_logs_failure

let decode_sandbox_logs_state = function
  | "available" -> Ok Sls_available
  | "no_instance" -> Ok Sls_no_instance
  | "no_local_stream" -> Ok Sls_no_local_stream
  | other -> Error (Printf.sprintf "unknown sandbox logs state %S" other)

let decode_sandbox_kata_alignment = function
  | None -> Ok None
  | Some "selectors_match" -> Ok (Some Ska_selectors_match)
  | Some "selectors_differ" -> Ok (Some Ska_selectors_differ)
  | Some "selectors_unavailable" -> Ok (Some Ska_selectors_unavailable)
  | Some other ->
      Error (Printf.sprintf "unknown kata_host_environment_alignment %S" other)

let decode_sandbox_log_instance json =
  let* sli_instance_id = Graphql_json_fields.req_string "instance_id" json in
  let* sli_instance_name = Graphql_json_fields.req_string "instance_name" json in
  let* sli_running = Graphql_json_fields.opt_bool "running" json in
  let* sli_stdout = Graphql_json_fields.req_string "stdout" json in
  let* sli_stderr = Graphql_json_fields.req_string "stderr" json in
  let* sli_error = Graphql_json_fields.opt_string "error" json in
  Ok
    { sli_instance_id
    ; sli_instance_name
    ; sli_running
    ; sli_stdout
    ; sli_stderr
    ; sli_error
    }

let decode_sandbox_logs_snapshot json =
  let* sl_keeper = Graphql_json_fields.req_string "keeper" json in
  let* sl_backend = Graphql_json_fields.opt_string "backend" json in
  let* raw_state = Graphql_json_fields.req_string "state" json in
  let* sl_state = decode_sandbox_logs_state raw_state in
  let* sl_reason = Graphql_json_fields.opt_string "reason" json in
  let* sl_reason_code = Graphql_json_fields.opt_string "reason_code" json in
  let* raw_alignment = Graphql_json_fields.opt_string "kata_host_environment_alignment" json in
  let* sl_kata_alignment = decode_sandbox_kata_alignment raw_alignment in
  let* sl_tail = Graphql_json_fields.req_int "tail" json in
  let* raw_instances = Graphql_json_fields.req_list "instances" json in
  let* sl_instances = Masc_result_list.map decode_sandbox_log_instance raw_instances in
  Ok
    { sl_keeper
    ; sl_backend
    ; sl_state
    ; sl_reason
    ; sl_reason_code
    ; sl_kata_alignment
    ; sl_tail
    ; sl_instances
    }

(* Runs directly on the caller's Eio fiber (main domain), never inside
   [Domain_pool_ref.submit_io_or_inline], because
   [Keeper_sandbox_control.logs_json] invokes [Process_eio.run_argv_with_status_split]
   which uses the main domain's [Eio.Switch], process manager, and clock. *)
let read_keeper_sandbox_logs ~(auth : Graphql_keeper_read_access.authorized) ~keeper ~tail :
    (sandbox_logs_result, Gql_field_error.t) result =
  let keeper_name = String.trim keeper in
  if String.equal keeper_name "" then
    Error (Gql_field_error.Failed "name is required")
  else
    let* () = require_sandbox_logs_access auth keeper_name in
    let tail = Option.value ~default:200 tail |> max 1 |> min 500 in
    let timeout_sec =
      Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io ()
    in
    let outcome =
      match Atomic.get sandbox_logs_reader_ref with
      | Some reader ->
          reader ~config:auth.Graphql_keeper_read_access.config ~keeper_name ~timeout_sec ~tail
      | None ->
          Keeper_sandbox_control.logs_json ~config:auth.Graphql_keeper_read_access.config ~keeper_name
            ~timeout_sec ~tail ()
    in
    match outcome with
    | Ok json -> (
        match decode_sandbox_logs_snapshot json with
        | Ok snap -> Ok (Slr_snapshot snap)
        | Error detail ->
            Error
              (Gql_field_error.Failed
                 ("sandbox logs projection decode failed: " ^ detail)))
    | Error Keeper_sandbox_control.Sandbox_logs_keeper_not_found ->
        Ok
          (Slr_not_found
             { slf_keeper = keeper_name
             ; slf_message = "unknown keeper: " ^ keeper_name
             })
    | Error (Keeper_sandbox_control.Sandbox_logs_meta_read_failed detail) ->
        Ok
          (Slr_meta_read_failed
             { slf_keeper = keeper_name; slf_message = detail })
    | Error (Keeper_sandbox_control.Sandbox_logs_backend_failed detail) ->
        Ok
          (Slr_backend_failed
             { slf_keeper = keeper_name; slf_message = detail })
