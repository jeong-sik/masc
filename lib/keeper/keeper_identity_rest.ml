(** See keeper_identity_rest.mli. *)

module Answer = Keeper_rest_answer
module Call = Keeper_identity_rest_call
module Key = Keeper_identity_rest_key
module Surface = Keeper_rest_surface
module Tools = Keeper_identity_tools

(* What the key is replaced by wherever the service's answer repeats it. *)
let scrubbed = "[REDACTED]"

(* What names a byte answer's blocks to the model. An attached service's
   answer is MCP's, and the projection says so unless the producer names
   itself. This answer came from a read over REST. *)
let resource_source = "REST read"

type transport =
  url:string ->
  headers:(string * string) list ->
  timeout_sec:float ->
  (Masc_http_client.response, Masc_http_client.failure) result

type 'clock http_request =
  ?clock:([> float Eio.Time.clock_ty ] as 'clock) Eio.Resource.t ->
  ?timeout_sec:float ->
  ?max_body_bytes:int ->
  ?resolved_addresses:Eio.Net.Ipaddr.v4v6 list ->
  ?path_encoding:[ `Default | `Unreserved ] ->
  method_:Masc_http_client.Pool.http_method ->
  url:string ->
  headers:(string * string) list ->
  ?body:string ->
  unit ->
  (Masc_http_client.response, Masc_http_client.failure) result

let production ~(clock : [> float Eio.Time.clock_ty ] Eio.Resource.t) ~(request : 'clock http_request) () =
  fun ~url ~headers ~timeout_sec ->
    request ~clock ~timeout_sec ~max_body_bytes:Tool_blob_store.max_served_bytes
      ~path_encoding:`Unreserved ~method_:`GET ~url ~headers ()
;;

(* The read's way to the service. An injected transport is a test's. One is
   built on a clock, the one given or the process's: a process with no clock
   cannot bound a request and makes none. *)
let resolved ?transport ?clock () =
  match transport with
  | Some transport -> Ok transport
  | None ->
    (match
       (match clock with Some clock -> Some clock | None -> Eio_context.get_clock_opt ())
     with
     | Some clock -> Ok (production ~clock ~request:Masc_http_client.request ())
     | None -> Error "this process has no clock to bound the read with; nothing was sent")
;;

(* A call this Keeper cannot make as it stands. Nothing was sent. *)
let refused message =
  Keeper_tool_execution.failure ~class_:Tool_result.Policy_rejection
    ~effect_disposition:Tool_result.Proven_pre_effect message
;;

(* An exception a library or the store raised inside the handler. Nothing
   was changed, and it is recorded where a failure of the read is. *)
let recorded_exception text =
  Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
    ~effect_disposition:Tool_result.Proven_pre_effect text
;;

(* What every execution of this handler ends with, one cut short by an
   exception included. The roots the projection stored are handed to the
   execution's owner, so that a stored answer lives as long as the
   execution does, however the call ended. *)
let keep ~retained execution = Keeper_tool_execution.with_retained_artifacts retained execution

(* How a failure of a read reaches the model and how it is recorded: what it
   says, and whether the same read may answer later. [later] is the model's
   [recoverable], and decides the class the execution is recorded under: a
   dependency that did not answer when the same read may answer later, and a
   runtime failure when it cannot. *)
type failure = { message : string; later : bool }

let describe_failure (tools : Tools.failure_tools) { message; later } =
  tools.failed ~recoverable:later
    ~error_class:(Some (if later then Agent_core.Types.Transient else Agent_core.Types.Deterministic))
    message
;;

let failure_of (failure : Answer.failure) ~shown =
  let message, later = Answer.failure_text failure ~shown in
  { message; later }
;;

let describe_retained_failure (tools : Tools.failure_tools) detail =
  tools.failed ~recoverable:false ~error_class:(Some Agent_core.Types.Unknown)
    ( "the service answered, but its answer could not be kept or read: " ^ detail
    ^ "; nothing was changed on the service" )
;;

(* [may_answer_later] is false for an answer that came back, and so for one
   that could not be kept: it is a runtime failure. *)
let execution ~retained ~may_answer_later (projection : Tools.call_projection) =
  let person text = Keeper_mcp_view.observed_text ~recorded:text projection.Tools.shared_view in
  let execution =
    match projection.Tools.tool_result with
    | Ok output ->
      Keeper_tool_execution.success_with_blocks
        ~content_blocks:output.Agent_core.Types.content_blocks
        (person output.Agent_core.Types.content)
    | Error error ->
      (* When the same read may answer later, the service or the way to it
         did not answer now: that is a dependency that did not answer, as it
         is for a read of an attached service's documents. *)
      Keeper_tool_execution.failure
        ~class_:
          (if may_answer_later then Tool_result.Dependency_unavailable else Tool_result.Runtime_failure)
        ~effect_disposition:Tool_result.Proven_pre_effect (person error.Agent_core.Types.message)
  in
  let execution = Keeper_tool_execution.with_whole_text projection.Tools.whole_text execution in
  let execution =
    match projection.Tools.model_artifact with
    | None -> execution
    | Some reference -> Keeper_tool_execution.with_model_artifact reference execution
  in
  keep ~retained execution
;;

let text_answer text : Mcp_client.tool_result =
  { Mcp_client.is_error = false
  ; text = ""
  ; contract = Mcp_output_contract.empty
  ; content = `List [ `Assoc [ "type", `String "text"; "text", `String text ] ]
  ; structured_content = None
  }
;;

(* One read as [list] tells it. The base address is left out: the address is
   the declaration's and is never the model's to choose. *)
let listed (read : Surface.read) =
  let param (param : Surface.param) =
    `Assoc
      ( [ "name", `String param.name
        ; "in", `String (match param.in_ with Surface.Path -> "path" | Surface.Query -> "query")
        ; "required", `Bool param.required
        ]
      @
      match param.description with
      | "" -> []
      | description -> [ "description", `String description ] )
  in
  `Assoc
    ( [ "name", `String read.name
      ; "description", `String read.description
      ; "path", `String read.path
      ; "params", `List (List.map param read.params)
      ]
    @
    match read.fields with
    | None -> []
    | Some fields -> [ "fields", `List (List.map (fun name -> `String name) fields) ] )
;;

(* The words of an exception the handler caught, redacted and cut as a
   failure's body is. Redaction is built never to raise. Should it raise
   anyway, the exception is named and its words left out: they may hold the
   key, and a second exception must not leave [handle]. *)
let exception_words ~redacted exn =
  let words () = Ok (Answer.failure_body (redacted (Printexc.to_string exn))) in
  match Cancel_safe.protect ~on_exn:(fun _ -> Error ()) words with
  | Ok text -> text
  | Error () ->
      Printf.sprintf
        "%s inside masc: its words are left out, and nothing was changed on the service"
        (Printexc.exn_slot_name exn)
;;

let handle ~(config : Workspace.config) ~keeper_name ?transport ?clock ~inline_ceiling_bytes ~args () =
  let base_path = config.Workspace.base_path in
  let key = ref None in
  let secrets = lazy (Keeper_secret_redaction.snapshot ~base_path ~keeper_name) in
  (* Redaction, whole and before anything is cut or split. The Keeper's
     other secrets go first, each whole as it is stored: were the key
     scrubbed first, it would split a longer secret that holds it and the
     start of that secret would stay. The key goes second, by a scrub of its
     own, because the redaction may not hold it: the key was changed, or its
     file could not be read. *)
  let redacted text =
    let without_secrets = Keeper_secret_redaction.redact_text (Lazy.force secrets) text in
    match !key with
    | None -> without_secrets
    | Some key -> String_util.replace_substring ~needle:key ~by:scrubbed without_secrets
  in
  let retained = ref [] in
  let shown answer =
    let projection =
      Tools.project ~resource_source ~base_path ~inline_ceiling_bytes:(inline_ceiling_bytes ())
        ~accepts_image_input:false
        ~retain_artifacts:(fun roots -> retained := roots)
        ~describe_failure ~describe_retained_failure answer
    in
    (* An answer that came back, kept or not, is not a failure that may
       answer later. *)
    let may_answer_later = match answer with Error failure -> failure.later | Ok _ -> false in
    execution ~retained:!retained ~may_answer_later projection
  in
  (* A failure's words. The service's own body is redacted whole and only
     then cut, so what the cut leaves is never a fragment of the key. The
     Retry-After of a rate limit is digits alone or is not told. *)
  let failed (failure : Answer.failure) =
    let shown =
      match failure with
      | Answer.Status { body; _ } ->
        (match Answer.failure_body (redacted body) with "" -> None | text -> Some text)
      | Answer.Way _ -> None
    in
    let failure = failure_of failure ~shown in
    Error { failure with message = redacted failure.message }
  in
  let send ~(rest : Surface.t) ~(read : Surface.read) ~url =
    match resolved ?transport ?clock () with
    | Error message -> refused message
    | Ok transport ->
      (* The key is read here, last: every check that can refuse the call
         has passed and the read has a way to the service, so a secret is
         read only when a request is about to be sent. *)
      (match Key.read ~base_path ~keeper_name ~token_env:rest.token_env with
       | Error message -> refused message
       | Ok token ->
         key := Some token;
         let headers = [ (rest.token_header, rest.token_prefix ^ token) ] in
         let timeout_sec = Env_config_runtime.Keeper_oauth.request_timeout_sec.read () in
         (match Answer.outcome_of ~fields:read.fields (transport ~url ~headers ~timeout_sec) with
          | Answer.Answered (Answer.Text body) -> shown (Ok (text_answer (redacted body)))
          | Answer.Answered (Answer.Bytes { content_type; bytes }) ->
            (* Bytes the model cannot read as text are kept as a byte artifact
               it reads by address, as an attached service's image document
               is. The type is the type and subtype alone ({Answer.media_type}),
               and it is redacted like everything else the service wrote. *)
            shown
              (Ok
                 (Keeper_identity_tools.read_answer_of_contents
                    [ Mcp_client_offer.Blob
                        { uri = read.name
                        ; mime_type = Some (redacted content_type)
                        ; base64 = Base64.encode_string (redacted bytes)
                        ; annotations = None
                        }
                    ]))
          | Answer.Failed failure -> shown (failed failure)))
  in
  Cancel_safe.protect
    ~on_exn:(fun exn -> keep ~retained:!retained (recorded_exception (exception_words ~redacted exn)))
    @@ fun () ->
  match Call.admit ~base_path ~keeper_name args with
  | Error message -> refused message
  | Ok (Call.Listing rest) ->
    shown (Ok (text_answer (Yojson.Safe.to_string (`List (List.map listed rest.reads)))))
  | Ok (Call.Reading { rest; read; url }) -> send ~rest ~read ~url
;;
