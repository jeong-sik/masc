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

(* Why a question was not asked, and whose it is to fix. [fields] are what
   a reader sorts the failure by, beside the message. *)
type refusal =
  { class_ : Tool_result.tool_failure_class
  ; message : string
  ; fields : (string * Yojson.Safe.t) list
  }

let caller message = { class_ = Tool_result.Workflow_rejection; message; fields = [] }
let sandbox message = { class_ = Tool_result.Dependency_unavailable; message; fields = [] }

(* [disposition] says whether the server may have run: a refusal before the
   session proves it did not, and a session that failed cannot say. *)
let failed ~start_time ~disposition ?(fields = []) { class_; message; fields = own } =
  Tool_result.make_err
    ~tool_name
    ~class_
    ~start_time
    ~data:(Tool_args.error_assoc ([ "message", `String message ] @ own @ fields))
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
let position_number ?default args key =
  match Json_util.get_int args key with
  | Some value when value >= 1 -> Ok value
  | Some value -> Error (Printf.sprintf "%s is counted from 1, got %d" key value)
  | None ->
    (match Json_util.assoc_member_opt key args, default with
     | Some _, _ -> Error (Printf.sprintf "%s must be a whole number" key)
     | None, Some n -> Ok n
     | None, None ->
       Error (Printf.sprintf "%s is required. Use the 1-based line from Grep." key))
;;

(* The outline is asked of a whole file; the other three of a name on a
   line, which the caller has to give. *)
let symbols_question = "symbols"

type asked =
  | At_name of
      { question : Lsp_questions.question
      ; line_index : int
      ; symbol : string
      ; occurrence : int
      }
  | Outline

let asked_of args =
  let* raw = required_string args "question" in
  match Lsp_questions.question_of_string raw with
  | Some question ->
    let* line = position_number args "line" in
    let* symbol = required_string args "symbol" in
    let* occurrence = position_number ~default:1 args "occurrence" in
    Ok (At_name { question; line_index = line - 1; symbol; occurrence })
  | None when String.equal raw symbols_question -> Ok Outline
  | None ->
    Error
      (Printf.sprintf "question must be definition, hover, references or %s, got %S"
         symbols_question raw)
;;

let string_of_asked = function
  | At_name { question; _ } -> Lsp_questions.string_of_question question
  | Outline -> symbols_question
;;

type request =
  { asked : asked
  ; language : Lsp_process_manager.language
  ; raw_path : string
  }

(* This is a spelling of the file, not a choice of sandbox or server root.
   The endpoint still confines the joined path and finds the nearest project. *)
let question_path args =
  let* path = required_string args "path" in
  let* () =
    if String.contains path '\000' then Error "path contains a NUL byte" else Ok ()
  in
  match Json_util.assoc_member_opt "endpoint" args, Json_util.assoc_member_opt "cwd" args with
  | Some _, _ -> Error "keeper_code_query only uses the Keeper's own sandbox"
  | None, None -> Ok path
  | None, Some _ ->
    let* cwd = required_string args "cwd" in
    if not (Filename.is_relative cwd) || String.contains cwd '\000'
    then Error "cwd must be a directory relative to the Keeper root"
    else if Filename.is_relative path then Ok (Filename.concat cwd path)
    else Ok path
;;

let request_of args =
  let* asked = asked_of args in
  let* raw_path = question_path args in
  let* language = Lsp_position.language_of ~path:raw_path in
  Ok { asked; language; raw_path }
;;

let validate_args args = Result.map (fun _ -> ()) (request_of args)
;;

(* What a Keeper asks. [question] alone decides whether a language server
   answers: a call that names one and misses the position is refused, not
   answered from the text, because the caller would read a text match as the
   exact answer. *)
type keeper_question =
  | Definitions_of of string
  | Outline_of_file
  | Ask_server of request

let given args key =
  match Json_util.assoc_member_opt key args with
  | None | Some `Null -> None
  | Some value -> Some value
;;

(* An argument that may be left out. Blank is left out, as for Grep. *)
let optional_string args key =
  match given args key with
  | None -> Ok None
  | Some (`String value) when String.contains value '\000' ->
    Error (Printf.sprintf "%s contains a NUL byte" key)
  | Some (`String value) -> Ok (String_util.trim_nonempty value)
  | Some _ -> Error (Printf.sprintf "%s must be text" key)
;;

let only_with_question args key =
  match given args key with
  | None -> Ok ()
  | Some _ ->
    Error
      (Printf.sprintf
         "%s is only for the language server: give question too, or leave %s out"
         key
         key)
;;

let keeper_question_of args =
  if Keeper_tool_effect_vocabulary.asks_language_server args
  then
    let* request = request_of args in
    match request.asked with
    | At_name _ -> Ok (Ask_server request)
    | Outline -> Error "question must be definition, hover or references. For a file's outline give path alone"
  else
    let* () = only_with_question args "line" in
    let* () = only_with_question args "occurrence" in
    let* () =
      match given args "endpoint" with
      | None -> Ok ()
      | Some _ -> Error "keeper_code_query only uses the Keeper's own sandbox"
    in
    let* symbol = optional_string args "symbol" in
    let* path = optional_string args "path" in
    let* (_ : string option) = optional_string args "cwd" in
    match symbol, path with
    | Some symbol, _ when String.exists (fun c -> c = '\n' || c = '\r') symbol ->
      Error "symbol must be one name on one line"
    | Some symbol, _ -> Ok (Definitions_of symbol)
    | None, Some _ -> Ok Outline_of_file
    | None, None ->
      Error
        "give symbol for where a name is defined and appears, path for a file's outline, or \
         question with path, line and symbol for the language server"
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
  match request.asked with
  | At_name { question; line_index; symbol; occurrence = _ } ->
    Printf.sprintf
      "%s of %s at %s:%d"
      (Lsp_questions.string_of_question question)
      symbol
      request.raw_path
      (line_index + 1)
  | Outline -> Printf.sprintf "%s of %s" symbols_question request.raw_path
;;

(* Where a missing program has to be put, for the Keeper and for the
   operator who reads the refusal (D8). *)
let where_to_install (meta : Keeper_meta_contract.keeper_meta) =
  match meta.sandbox_profile, meta.sandbox_image with
  | Keeper_types_profile_sandbox.Micro_vm, Some image ->
    Printf.sprintf
      "The microVM image %S does not have it: the operator installs it in that image or \
       gives this Keeper another sandbox_image."
      image
  | Keeper_types_profile_sandbox.Docker, Some image ->
    Printf.sprintf
      "The Docker image %S does not have it: the operator installs it in that image or \
       gives this Keeper another sandbox_image."
      image
  | Keeper_types_profile_sandbox.Micro_vm, None ->
    "This Keeper's microVM image does not have it: the operator installs it in the image \
     or gives this Keeper another sandbox_image."
  | Keeper_types_profile_sandbox.Remote_ssh, _ ->
    "The operator installs it on this Keeper's endpoint."
  | Keeper_types_profile_sandbox.Docker, None ->
    "The operator installs it where this Keeper's sandbox runs."
;;

let sandbox_image_field (meta : Keeper_meta_contract.keeper_meta) =
  ( "sandbox_image"
  , match meta.sandbox_image with
    | Some image -> `String image
    | None -> `Null )
;;

(* Known before the session opens, so it is told apart from a server that
   started and died (D2); the fields are what a week of refusals is counted
   by -- the language, what was missing, and the image (D8). *)
let server_unavailable ~(meta : Keeper_meta_contract.keeper_meta) ~language missing =
  let lang = Lsp_process_manager.lang_id_of_language language in
  let what, missing_json =
    match missing with
    | Document.Program { program } ->
      let where =
        if not (String.contains program '/')
        then "is not on this sandbox's PATH"
        else if Filename.is_relative program
        then "is not an executable file under the question's project root"
        else "is not an executable file in this sandbox"
      in
      ( Printf.sprintf "The %s language server %s %s." lang program where
      , `Assoc [ "program", `String program ] )
    | Document.Interpreter { executable; interpreter } ->
      ( Printf.sprintf
          "The %s language server %s needs the interpreter %s, which this sandbox does not \
           have."
          lang
          executable
          interpreter
      , `Assoc [ "executable", `String executable; "interpreter", `String interpreter ] )
  in
  { class_ = Tool_result.Dependency_unavailable
  ; message = what ^ " " ^ where_to_install meta
  ; fields =
      [ "failure", `String "server_unavailable"
      ; "language", `String lang
      ; "missing", missing_json
      ; sandbox_image_field meta
      ]
  }
;;

(* Classed the way Read classes the same refusal of the same path. *)
let document_refusal ~(meta : Keeper_meta_contract.keeper_meta) ~language ~raw_path = function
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
    { class_; message = Keeper_sandbox_read_backend.read_error_to_string error; fields = [] }
  | Document.Document_too_large { limit_bytes } ->
    caller (Printf.sprintf "%s exceeds the LSP document limit of %d bytes" raw_path limit_bytes)
  | Document.Server_missing missing -> server_unavailable ~meta ~language missing
  | Document.Read_failed detail ->
    sandbox (Printf.sprintf "%s could not be read in the sandbox: %s" raw_path detail)
;;

type prepared =
  { keeper_root : string
  ; document : Lsp_questions.document
  ; root : string
  ; lsp_request : Lsp_questions.request
  ; server : Document.server
  }

(* Only the caller can choose another position. The next question must
   reopen the file and pass the same checks and Gate as any other call. *)
let position_refusal ~text ~symbol message =
  match Lsp_position.unique_literal_line ~text ~symbol with
  | None -> caller (message ^ ". Check the current spelling and line with Grep.")
  | Some line ->
    let hint = Printf.sprintf ". One literal match on line %d. Verify it before retrying." line in
    { (caller (message ^ hint)) with
      fields =
        [ "literal_candidate", `Assoc [ "line", `Int line; "occurrence", `Int 1 ] ] }
;;

(* Everything the question needs, read on the sandbox side before the
   session holds the endpoint lease (D3). The refusals name the path the
   Keeper gave. *)
let prepare
      ~endpoint
      ~(config : Workspace.config)
      ~(meta : Keeper_meta_contract.keeper_meta)
      ~program
      request
  =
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
    Document.read
      ~runner
      ~keeper_root
      ~path
      ~language:request.language
      ~question:
        (match request.asked with
         | At_name { question; _ } -> Some question
         | Outline -> None)
      ~program
    |> Result.map_error
         (document_refusal ~meta ~language:request.language ~raw_path:request.raw_path)
  in
  let document = observed.Document.document in
  let* root, reference_index, server =
    match observed.Document.project with
    | Document.Project { root; reference_index; server } -> Ok (root, reference_index, server)
    | Document.No_project { markers } ->
      Error (caller (Lsp_position.not_in_a_project ~path:request.raw_path ~markers))
  in
  let* lsp_request =
    match request.asked with
    | Outline -> Ok Lsp_questions.Outline
    | At_name { question; line_index; symbol; occurrence } ->
      let refusal = position_refusal ~text:document.text ~symbol in
      let* line =
        Lsp_position.line_of_document
          { document with Lsp_questions.path = request.raw_path }
          ~line_index
        |> Result.map_error refusal
      in
      let* character =
        Lsp_position.column_of ~line ~symbol ~occurrence ~line_number:(line_index + 1)
        |> Result.map_error refusal
      in
      let* () =
        Lsp_questions.reference_index_answer ~question reference_index
        |> Result.map_error caller
      in
      Ok (Lsp_questions.At { question; line = line_index; character })
  in
  Ok { keeper_root; document; root; lsp_request; server }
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
  | Keeper_sandbox_remote.Stdio_request.Effect_box_unavailable reason -> reason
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
  | Keeper_sandbox_remote_stdio.Runtime_unavailable reason
  | Keeper_sandbox_remote_stdio.Connection_not_ready reason -> reason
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
       | Keeper_sandbox_remote_stdio.Runtime_unavailable _
       | Keeper_sandbox_remote_stdio.Connection_not_ready _ ) as failure) ->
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
    , { class_; message = Format.asprintf "%a" Lsp_questions.pp_error error; fields = [] }
    , Tool_result.Effect_outcome_unknown )
;;

(* An outline entry as the other answers spell positions: lines and
   columns from 1. The kind goes out by name with its LSP number, so a kind
   newer than the name list is still told apart. *)
let rec symbol_json (symbol : Lsp_questions.symbol) =
  `Assoc
    [ "name", `String symbol.name
    ; "kind", `String (Lsp_questions.Symbol_kind.to_string symbol.kind)
    ; "kind_code", `Int (Lsp_questions.Symbol_kind.code symbol.kind)
    ; ( "detail"
      , match symbol.detail with
        | Some detail -> `String detail
        | None -> `Null )
    ; "line", `Int (symbol.line + 1)
    ; "character", `Int (symbol.character + 1)
    ; "end_line", `Int (symbol.end_line + 1)
    ; "children", `List (List.map symbol_json symbol.children)
    ]
;;

let answered ~start_time ~endpoint ~keeper_root ~question ~timing = function
  | Lsp_questions.Symbols symbols ->
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`Assoc
            ([ "question", `String question; "symbols", `List (List.map symbol_json symbols) ]
             @ timing))
      ()
    |> Keeper_tool_execution.of_tool_result
  | Lsp_questions.Locations locations ->
    let locations, check = placed ~endpoint ~keeper_root locations in
    Tool_result.make_ok
      ~tool_name
      ~start_time
      ~data:
        (`Assoc
            ([ "question", `String question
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
            ([ "question", `String question
             ; ( "text"
               , match text with
                 | Some text -> `String text
                 | None -> `Null )
             ]
             @ timing))
      ()
    |> Keeper_tool_execution.of_tool_result
;;

(* An interpreter the check did not read is said in the result, answered or
   not, so a server that then exits is not read as a missing one (D2). *)
let server_note = function
  | Document.Found -> []
  | Document.Interpreter_unchecked { first_line } -> [ "interpreter_unchecked", `String first_line ]
  | Document.Interpreter_header_incomplete ->
    [ "interpreter_unchecked", `String "The preflight could not read a complete interpreter line." ]
;;

let ask ~start_time ~endpoint ~clock ~servers ~config ~meta ~(authorize : authorize) ~args request =
  let language = request.language in
  let _command, argv = servers language in
  match argv with
  | [] ->
    refused
      ~start_time
      (sandbox
         (Printf.sprintf
            "no command is configured for the %s language server"
            (Lsp_process_manager.lang_id_of_language language)))
  | program :: _ ->
    (match prepare ~endpoint ~config ~meta ~program request with
     | Error refusal -> refused ~start_time refusal
     | Ok { keeper_root; document; root; lsp_request; server } ->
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
                ~request:lsp_request
                ~on_dispatch:(fun () -> (Ok () : (unit, string) result))
            in
            let timing =
              elapsed ~gate_ms ~session_ms:(Tool_timing.elapsed_ms session_started)
              @ server_note server
            in
            match asked with
            | Ok answer ->
              answered ~start_time ~endpoint ~keeper_root ~question:(string_of_asked request.asked)
                ~timing answer
            | Error failure ->
              let kind, refusal, disposition = session_failure ~budget_sec failure in
              failed ~start_time ~disposition ~fields:([ "failure", `String kind ] @ timing) refusal))
;;

let handle_with_endpoint ~endpoint ~clock ~servers ~config ~meta ~authorize ~args =
  let start_time = Tool_timing.start () in
  match request_of args with
  | Error message -> refused ~start_time (caller message)
  | Ok request -> ask ~start_time ~endpoint ~clock ~servers ~config ~meta ~authorize ~args request
;;

(* --- a name, or a file's outline ------------------------------------------ *)

(* Classed the way Read classes the same refusal of the same path. *)
let lookup_refusal ~meta ~raw_path : Keeper_sandbox_code_lookup.refusal -> refusal =
  let path_refusal said =
    { class_ = Tool_result.Policy_rejection
    ; message = Printf.sprintf "%s: %s" raw_path said
    ; fields = []
    }
  in
  let unproven said =
    { class_ = Tool_result.Runtime_failure
    ; message = Printf.sprintf "%s: %s" raw_path said
    ; fields = []
    }
  in
  let missing program said =
    { class_ = Tool_result.Dependency_unavailable
    ; message = said ^ " " ^ where_to_install meta
    ; fields =
        [ "failure", `String "program_missing"
        ; "missing", `Assoc [ "program", `String program ]
        ; sandbox_image_field meta
        ]
    }
  in
  function
  | Path_missing -> path_refusal "nothing is there"
  | Not_a_file_or_directory -> path_refusal "it is neither a file nor a folder"
  | Is_a_directory ->
    path_refusal "it is a folder. Give symbol with it to look for a name there, or name one file"
  | Outside_root -> path_refusal "it leads outside your Keeper root"
  | Name_breaks_line ->
    path_refusal "Ctags cannot be given a file whose name holds a line break. Use Read"
  | Confidential_path -> path_refusal "it names a confidential file or folder"
  | Place_changed -> unproven "the place changed during the lookup. Ask again"
  | Enter_failed -> unproven "it could not be entered"
  | Unresolved -> unproven "the sandbox could not resolve it"
  | Root_moved -> unproven "the Keeper root no longer resolves to the folder it was configured as"
  | Rg_missing -> missing "rg" "Looking a name up needs ripgrep (rg)."
  | Ctags_missing ->
    missing "ctags" "A file's outline needs Universal Ctags with JSON output."
;;

let lookup_failure ~meta ~raw_path = function
  | Keeper_code_lookup.Lane (Keeper_sandbox_tree_read.Refused refusal) ->
    lookup_refusal ~meta ~raw_path refusal
  | Keeper_code_lookup.Lane
      (Keeper_sandbox_tree_read.Not_running detail | Keeper_sandbox_tree_read.Unreadable detail) ->
    sandbox (Printf.sprintf "%s could not be read in the sandbox: %s" raw_path detail)
  | Keeper_code_lookup.Search_failed ->
    { class_ = Tool_result.Runtime_failure
    ; message = Printf.sprintf "%s: rg ended with an error before it found anything" raw_path
    ; fields = []
    }
  | Keeper_code_lookup.Unknown_language file ->
    caller (Printf.sprintf "%s: Ctags does not read this kind of file. Use Read." file)
  | Keeper_code_lookup.Outline_unfinished ending ->
    { class_ = Tool_result.Runtime_failure
    ; message =
        Printf.sprintf
          "%s: Ctags %s"
          raw_path
          (match ending with
           | Keeper_sandbox_code_lookup.Out_of_time -> "did not finish in the time a read has"
           | Keeper_sandbox_code_lookup.Finished -> "gave more than an outline holds. Use Grep"
           | Keeper_sandbox_code_lookup.Ended_badly -> "ended before it finished the file")
    ; fields = []
    }
;;

(* Where the call's [cwd] and [path] lead, spelled as Grep spells them. *)
let lookup_path ~config ~(meta : Keeper_meta_contract.keeper_meta) args =
  let* args =
    match meta.sandbox_profile with
    | Keeper_types_profile_sandbox.Docker | Keeper_types_profile_sandbox.Micro_vm -> Ok args
    | Keeper_types_profile_sandbox.Remote_ssh ->
      Keeper_sandbox_remote_lane.workspace_root ~config ~meta
      |> Result.map_error (fun detail ->
        sandbox ("the Keeper's sandbox is not reachable: " ^ detail))
      |> Result.map (fun remote_workspace_root ->
        Keeper_workspace_namespace.project_file_args ~remote_workspace_root ~config ~meta args)
  in
  let of_path_refusal ({ failure_class; message } : Keeper_alerting_path.path_refusal) =
    { class_ = failure_class; message; fields = [] }
  in
  let* host_path =
    (let* host_path = Keeper_tool_execute_path.resolve_tool_read_path ~config ~meta ~args in
     let* () = Keeper_sandbox_containment.check_read_target ~config ~meta ~target:host_path in
     Ok host_path)
    |> Result.map_error of_path_refusal
  in
  Keeper_sandbox_read_backend.confined_path_of_host ~config ~meta ~host_path
  |> Result.map_error (fun detail ->
    { class_ = Tool_result.Policy_rejection; message = detail; fields = [] })
;;

let look_up ~start_time ~run ~config ~meta ~args read =
  let spelled key = Result.value (optional_string args key) ~default:None in
  let raw_path =
    match spelled "path", spelled "cwd" with
    | Some path, (Some _ | None) -> path
    | None, Some cwd -> cwd
    | None, None -> "your Keeper root"
  in
  let budget_sec = Env_config_sandbox.Shell_timeout.timeout_sec ~bucket:Read () in
  let answer =
    let* { Keeper_sandbox_read_backend.path; root } = lookup_path ~config ~meta args in
    read ~run ~budget_sec ~root ~path |> Result.map_error (lookup_failure ~meta ~raw_path)
  in
  match answer with
  | Ok text -> Keeper_tool_execution.success text
  | Error refusal -> refused ~start_time refusal
;;

let docker_refusal =
  "A question runs a language server inside this Keeper's sandbox, and a Docker \
   sandbox has no session to run one in (remote_ssh and microVM do). The server does \
   not run on the host instead. symbol or path without question works here."
;;

let handle ~turn_sandbox_factory ~config ~(meta : Keeper_meta_contract.keeper_meta) ~authorize ~name ~args =
  if not (String.equal name tool_name)
  then None
  else (
    Keeper_sandbox_remote.with_workspace_dispatch @@ fun () ->
    let start_time = Tool_timing.start () in
    let refuse refusal = Some (refused ~start_time refusal) in
    try
      (* The arguments are checked before the endpoint is reached: reaching
         it may preflight an SSH endpoint or start a microVM guest. *)
      let look_up read =
        let run = Keeper_sandbox_code_lookup.run_in_sandbox ~turn_sandbox_factory ~config ~meta in
        Some (look_up ~start_time ~run ~config ~meta ~args read)
      in
      match keeper_question_of args with
      | Error message -> refuse (caller message)
      | Ok (Definitions_of symbol) -> look_up (Keeper_code_lookup.by_name ~symbol)
      | Ok Outline_of_file -> look_up Keeper_code_lookup.outline
      | Ok (Ask_server request) ->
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
           ; fields = []
           }))
;;
