(** See [keeper_tool_code_query.mli]. *)

(* The name lives in config/tools/keeper_code_query.toml and reaches here
   through the schema, so the tool cannot answer to a name the definition does
   not declare. *)
let tool_name = (Tools.code_query_schema : Masc_domain.tool_schema).name

open Result.Syntax

module Document = Keeper_lsp_sandbox_document
module Session = Keeper_lsp_sandbox_session

type authorize =
  input:Yojson.Safe.t ->
  call_summary:string option ->
  (unit -> Keeper_tool_execution.t) ->
  Keeper_tool_execution.t

(* Why a question was not asked, and whose it is to fix. *)
type refusal =
  { class_ : Tool_result.tool_failure_class
  ; message : string
  }

let caller message = { class_ = Tool_result.Workflow_rejection; message }
let sandbox message = { class_ = Tool_result.Dependency_unavailable; message }

(* [disposition] says whether the server may have run: a refusal before the
   session proves it did not, and a session that failed cannot say. *)
let failed ~start_time ~disposition ?(fields = []) { class_; message } =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~start_time
    ~data:(Tool_args.error_assoc ([ "message", `String message ] @ fields))
    message
  |> Keeper_tool_execution.of_tool_result ~failure_effect_disposition:disposition
;;

let refused ~start_time refusal =
  failed ~start_time ~disposition:Tool_result.Proven_pre_effect refusal
;;

let required_string args key =
  match Json_util.get_string args key with
  | Some value ->
    (match String_util.trim_nonempty value with
     | Some value -> Ok value
     | None -> Error (Printf.sprintf "%s must not be blank" key))
  | None -> Error (Printf.sprintf "%s is required" key)
;;

(* [Grep] and [Read] number lines from 1 and so does this tool; LSP numbers
   from 0. The conversion is here so the Keeper never has to hold both. *)
let required_one_based args key =
  match Json_util.get_int args key with
  | Some value when value >= 1 -> Ok (value - 1)
  | Some value -> Error (Printf.sprintf "%s is counted from 1, got %d" key value)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let optional_occurrence args =
  match Json_util.get_int args "occurrence" with
  | None -> Ok 1
  | Some value when value >= 1 -> Ok value
  | Some value -> Error (Printf.sprintf "occurrence is counted from 1, got %d" value)
;;

let question_of args =
  let* raw = required_string args "question" in
  match Lsp_questions.question_of_string raw with
  | Some question -> Ok question
  | None ->
    Error (Printf.sprintf "question must be definition, hover or references, got %S" raw)
;;

type request =
  { question : Lsp_questions.question
  ; language : Lsp_process_manager.language
  ; raw_path : string
  ; line_index : int
  ; symbol : string
  ; occurrence : int
  }

let request_of args =
  let* question = question_of args in
  let* raw_path = required_string args "path" in
  let* language = Lsp_position.language_of ~path:raw_path in
  let* line_index = required_one_based args "line" in
  let* symbol = required_string args "symbol" in
  let* occurrence = optional_occurrence args in
  Ok { question; language; raw_path; line_index; symbol; occurrence }
;;

(* The Gate stores the call and what it would run. Replay reads the call
   back; the server and root are recomputed and the Gate compares them. *)
let gate_input ~args ~argv ~root ~(document : Lsp_questions.document) =
  `Assoc
    [ "call", args
    ; "server", `Assoc [ "argv", `List (List.map (fun arg -> `String arg) argv); "root", `String root ]
    ; "document", `String document.path
    ]
;;

let call_of_gate_input = function
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "call") fields with
     | [ (_, (`Assoc _ as call)) ] -> Ok call
     | [ _ ] -> Error "the stored keeper_code_query call is not an object"
     | [] -> Error "the stored keeper_code_query input has no call"
     | _ :: _ :: _ -> Error "the stored keeper_code_query input repeats its call")
  | _ -> Error "the stored keeper_code_query input is not an object"
;;

let call_summary request =
  Printf.sprintf
    "%s of %s at %s:%d"
    (Lsp_questions.string_of_question request.question)
    request.symbol
    request.raw_path
    (request.line_index + 1)
;;

(* Classed the way Read classes the same refusal of the same path. *)
let document_refusal ~(meta : Keeper_meta_contract.keeper_meta) ~raw_path = function
  | Document.Refused refusal ->
    let profile_label = Keeper_types_profile.sandbox_profile_to_string meta.sandbox_profile in
    let error =
      Keeper_sandbox_read_backend.read_error_of_refusal ~profile_label ~visible_path:raw_path refusal
    in
    let class_ =
      match error with
      | Keeper_sandbox_read_backend.Missing_file _
      | Keeper_sandbox_read_backend.Not_a_file _
      | Keeper_sandbox_read_backend.Read_refused _ -> Tool_result.Policy_rejection
      | Keeper_sandbox_read_backend.Read_failed _ -> Tool_result.Runtime_failure
    in
    { class_; message = Keeper_sandbox_read_backend.read_error_to_string error }
  | Document.Document_too_large { limit_bytes } ->
    caller (Printf.sprintf "%s exceeds the LSP document limit of %d bytes" raw_path limit_bytes)
  | Document.Read_failed detail ->
    sandbox (Printf.sprintf "%s could not be read in the sandbox: %s" raw_path detail)
;;

type prepared =
  { keeper_root : string
  ; document : Lsp_questions.document
  ; root : string
  ; character : int
  }

(* Everything the question needs, read on the sandbox side before the
   session holds the endpoint lease (D3). The refusals name the path the
   Keeper gave. *)
let prepare ~endpoint ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) request =
  (* Spelled as Read spells it, so the open checks the root the same way. *)
  let keeper_root = Keeper_remote_path.normalize_remote (Keeper_sandbox_remote.workspace_root endpoint) in
  let* lane = Keeper_sandbox_remote_lane.path_lane meta |> Result.map_error sandbox in
  let* path =
    Keeper_remote_path.host_to_remote
      ~lane
      ~base_path:config.base_path
      ~remote_workspace_root:keeper_root
      ~keeper:meta.name
      request.raw_path
    |> Result.map_error (fun refusal ->
      caller
        (Printf.sprintf
           "%s: %s"
           request.raw_path
           (Keeper_remote_path.jail_refusal_to_string refusal)))
  in
  let runner =
    Keeper_sandbox_remote.runner
      ~stdout_mode:Keeper_sandbox_remote.Text_capture
      ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
      endpoint
  in
  let* observed =
    Document.read ~runner ~keeper_root ~path ~language:request.language ~question:request.question
    |> Result.map_error (document_refusal ~meta ~raw_path:request.raw_path)
  in
  let document = observed.Document.document in
  let* line =
    Lsp_position.line_of_document
      { document with Lsp_questions.path = request.raw_path }
      ~line_index:request.line_index
    |> Result.map_error caller
  in
  let* character =
    Lsp_position.column_of
      ~line
      ~symbol:request.symbol
      ~occurrence:request.occurrence
      ~line_number:(request.line_index + 1)
    |> Result.map_error caller
  in
  let* root =
    match observed.Document.project with
    | Document.Project { root; reference_index } ->
      let* () =
        Lsp_questions.reference_index_answer ~question:request.question reference_index
        |> Result.map_error caller
      in
      Ok root
    | Document.No_project { markers } ->
      Lsp_position.root_of_resolution
        ~path:request.raw_path
        (Lsp_project_root.No_project_root { file = document.path; markers })
      |> Result.map_error caller
  in
  Ok { keeper_root; document; root; character }
;;

(* --- the answer ---------------------------------------------------------- *)

let below ~root path =
  let prefix = root ^ Filename.dir_sep in
  if String.equal path root
  then Some "."
  else if String.starts_with ~prefix path
  then Some (String.sub path (String.length prefix) (String.length path - String.length prefix))
  else None
;;

(* A definition often lands outside the Keeper's tree -- the standard
   library, an opam package. Saying which side it fell on beats a path the
   Keeper cannot open and is not told why. Read opens the file a name
   resolves to, so that file decides the side: a link in the tree that
   leads out is outside, and a link elsewhere that leads in is inside. The
   names are resolved on the endpoint in one command, after the session has
   closed. A name that does not resolve is placed as it is spelled. *)
let placed ~endpoint ~keeper_root (locations : Lsp_questions.location list) =
  let names =
    List.map (fun (location : Lsp_questions.location) -> location.path) locations
    |> List.sort_uniq String.compare
  in
  let runner =
    Keeper_sandbox_remote.runner
      ~timeout_sec:(Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read ())
      endpoint
  in
  let resolved, check =
    match Document.realpaths ~runner names with
    | Ok pairs -> pairs, []
    | Error detail -> [], [ "locations_unresolved", `String detail ]
  in
  let place (location : Lsp_questions.location) =
    let file =
      match List.assoc_opt location.path resolved with
      | Some (Some real) -> real
      | Some None | None -> location.path
    in
    let inside_as = below ~root:keeper_root file in
    `Assoc
      [ "path", `String (Option.value inside_as ~default:file)
      ; "in_workspace", `Bool (Option.is_some inside_as)
      ; "line", `Int (location.line + 1)
      ; "character", `Int (location.character + 1)
      ]
  in
  List.map place locations, check
;;

let elapsed ~gate_ms ~session_ms =
  [ "elapsed_ms", `Assoc [ "gate", `Float gate_ms; "session", `Float session_ms ] ]
;;

let session_refusal_text = function
  | Keeper_sandbox_remote.Stdio_request.Docker_unavailable ->
    "a Docker sandbox has no stdio session"
  | Keeper_sandbox_remote.Stdio_request.Mode_unavailable reason -> reason
  | Keeper_sandbox_remote.Stdio_request.Invalid_request reason -> reason
  | Keeper_sandbox_remote.Stdio_request.Probe_unavailable reason ->
    "the endpoint's shim did not answer its probe: " ^ reason
  | Keeper_sandbox_remote.Stdio_request.Interactive_unavailable { major = _; capabilities } ->
    Printf.sprintf
      "the endpoint's shim cannot hold an interactive session (it offers: %s)"
      (String.concat ", " capabilities)
;;

let carrier_text : string Keeper_sandbox_remote_stdio.failure -> string = function
  | Keeper_sandbox_remote_stdio.Refused refusal -> session_refusal_text refusal
  | Keeper_sandbox_remote_stdio.Dispatch_declined reason -> reason
  | Keeper_sandbox_remote_stdio.Process_unavailable (Process_eio.Runtime_unavailable reason) ->
    reason
  | Keeper_sandbox_remote_stdio.Process_unavailable (Process_eio.Spawn_refused _) ->
    "the session's carrier process could not start"
  | Keeper_sandbox_remote_stdio.Guest_unavailable error ->
    Keeper_guest_socket.stdio_error_to_string error
  | Keeper_sandbox_remote_stdio.Runtime_unavailable reason -> reason
  | Keeper_sandbox_remote_stdio.Host_timeout -> "the host's budget for the session ran out"
;;

(* What a failed question says, the word a Keeper and an operator sort it
   by -- a server that is not there, one that died, or time that ran out
   (D2) -- and whether the server may have run. *)
let session_failure ~budget_sec = function
  | Session.Not_prepared refusal ->
    ( "not_prepared"
    , sandbox ("the sandbox refused the session: " ^ session_refusal_text refusal)
    , Tool_result.Proven_pre_effect )
  | Session.Session_failed
      (( Keeper_sandbox_remote_stdio.Refused _ | Keeper_sandbox_remote_stdio.Dispatch_declined _
       | Keeper_sandbox_remote_stdio.Process_unavailable _
       | Keeper_sandbox_remote_stdio.Runtime_unavailable _ ) as failure) ->
    (* Each of these ends before the carrier sends a request byte. *)
    ( "session_failed"
    , sandbox ("the sandbox session did not run: " ^ carrier_text failure)
    , Tool_result.Proven_pre_effect )
  | Session.Session_failed
      (( Keeper_sandbox_remote_stdio.Guest_unavailable _ | Keeper_sandbox_remote_stdio.Host_timeout )
       as failure) ->
    ( "session_failed"
    , sandbox ("the sandbox session did not run: " ^ carrier_text failure)
    , Tool_result.Effect_outcome_unknown )
  | Session.Session_budget_expired ->
    ( "session_budget_expired"
    , sandbox
        (Printf.sprintf
           "the language server did not answer within the session budget of %gs"
           budget_sec)
    , Tool_result.Effect_outcome_unknown )
  | Session.Server_exited { exit; signal } ->
    ( "server_exited"
    , sandbox
        (Printf.sprintf
           "the language server ended before it answered (exit %s, signal %s)"
           (Option.fold ~none:"none" ~some:string_of_int exit)
           (Option.fold ~none:"none" ~some:string_of_int signal))
    , Tool_result.Effect_outcome_unknown )
  | Session.Shim_failed { shim_error } ->
    ( "shim_failed"
    , sandbox ("the sandbox could not start the language server: " ^ shim_error)
    , Tool_result.Effect_outcome_unknown )
  | Session.Question_failed error ->
    let class_ =
      match error with
      | Lsp_questions.Server
          (Lsp_workspace_pool.Server_unavailable _ | Lsp_workspace_pool.Server_failed _) ->
        Tool_result.Dependency_unavailable
      | Lsp_questions.Unparsed_answer _ -> Tool_result.Runtime_failure
    in
    ( "question_failed"
    , { class_; message = Format.asprintf "%a" Lsp_questions.pp_error error }
    , Tool_result.Effect_outcome_unknown )
;;

let answered ~start_time ~endpoint ~keeper_root ~question ~timing = function
  | Lsp_questions.Locations locations ->
    let locations, check = placed ~endpoint ~keeper_root locations in
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`Assoc
            ([ "question", `String (Lsp_questions.string_of_question question)
             ; "locations", `List locations
             ]
             @ check
             @ timing))
      ()
    |> Keeper_tool_execution.of_tool_result
  | Lsp_questions.Hover_text text ->
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`Assoc
            ([ "question", `String (Lsp_questions.string_of_question question)
             ; ( "text"
               , match text with
                 | Some text -> `String text
                 | None -> `Null )
             ]
             @ timing))
      ()
    |> Keeper_tool_execution.of_tool_result
;;

let ask ~start_time ~endpoint ~clock ~servers ~config ~meta ~(authorize : authorize) ~args request =
  match prepare ~endpoint ~config ~meta request with
  | Error refusal -> refused ~start_time refusal
  | Ok { keeper_root; document; root; character } ->
       let language = request.language in
       let _command, argv = servers language in
       let budget_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Io () in
       (* The Gate runs before the session, not as its [on_dispatch]: that
          hook runs under the endpoint lease, and a judge turn or an operator
          answering there would hold every other session on the endpoint. *)
       let gate_started = Tool_timing.start () in
       authorize
         ~input:(gate_input ~args ~argv ~root ~document)
         ~call_summary:(Some (call_summary request))
         (fun () ->
            let gate_ms = Tool_timing.elapsed_ms gate_started in
            let session_started = Tool_timing.start () in
            let asked =
              Session.ask
                ~endpoint
                ~timeout_sec:budget_sec
                ~clock
                ~servers
                ~language
                ~workspace_root:root
                ~document
                ~line:request.line_index
                ~character
                ~question:request.question
                ~on_dispatch:(fun () -> (Ok () : (unit, string) result))
            in
            let timing = elapsed ~gate_ms ~session_ms:(Tool_timing.elapsed_ms session_started) in
            match asked with
            | Ok answer ->
              answered ~start_time ~endpoint ~keeper_root ~question:request.question ~timing answer
            | Error failure ->
              let kind, refusal, disposition = session_failure ~budget_sec failure in
              failed ~start_time ~disposition ~fields:([ "failure", `String kind ] @ timing) refusal)
;;

let handle_with_endpoint ~endpoint ~clock ~servers ~config ~meta ~authorize ~args =
  let start_time = Tool_timing.start () in
  match request_of args with
  | Error message -> refused ~start_time (caller message)
  | Ok request -> ask ~start_time ~endpoint ~clock ~servers ~config ~meta ~authorize ~args request
;;

let docker_refusal =
  "keeper_code_query runs a language server inside this Keeper's sandbox, and a \
   Docker sandbox has no session to run one in (remote_ssh and microVM do). The \
   server does not run on the host instead."
;;

let handle ~turn_sandbox_factory ~config ~(meta : Keeper_meta_contract.keeper_meta) ~authorize ~name ~args =
  if not (String.equal name tool_name)
  then None
  else (
    let start_time = Tool_timing.start () in
    let refuse refusal = Some (refused ~start_time refusal) in
    try
      (* The arguments are checked before the endpoint is reached: reaching
         it may preflight an SSH endpoint or start a microVM guest. *)
      match request_of args with
      | Error message -> refuse (caller message)
      | Ok request ->
        (match meta.sandbox_profile, Eio_context.get_clock_opt () with
         | Keeper_types_profile_sandbox.Docker, _ -> refuse (sandbox docker_refusal)
         | (Remote_ssh | Micro_vm), None ->
           refuse (sandbox "a language server needs the Eio clock, and none is set here")
         | (Remote_ssh | Micro_vm), Some clock ->
           let cwd = Keeper_sandbox_repo_path.playground_root_no_create ~config ~meta in
           (match
              Keeper_sandbox_remote_lane.endpoint ?turn_sandbox_factory ~config ~meta ~cwd ()
            with
            | Error detail -> refuse (sandbox ("the Keeper's sandbox is not reachable: " ^ detail))
            | Ok endpoint ->
              Some
                (ask
                   ~start_time
                   ~endpoint
                   ~clock
                   ~servers:(Runtime.lsp_servers ())
                   ~config
                   ~meta
                   ~authorize
                   ~args
                   request)))
    with
    | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
    | exn ->
      Some
        (failed
           ~start_time
           ~disposition:Tool_result.Effect_outcome_unknown
           { class_ = Tool_result.Runtime_failure
           ; message = Printf.sprintf "code query failed: %s" (Printexc.to_string exn)
           }))
;;
