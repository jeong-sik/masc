module Fields = Json_decode_fields
module Verification = Runtime_verification
module Wire = Runtime_models_wire
open Result.Syntax

type settings =
  { content : string
  ; config : Runtime_schema.config
  }

let settings ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Runtime_toml.read_file path
  |> Result.map (fun (content, config) -> { content; config })
  |> Result.map_error (fun unread ->
    Runtime_config_error.to_diagnostic_text
      ~config_path:(Filename.basename path)
      (File_unread unread))
;;

type guard =
  | Unpinned
  | Pinned of
      { check_id : string
      ; expected_revision : Runtime_config_projection.config_source_revision
      }

type request =
  { steps : Runtime_schema.order_step list
  ; guard : guard
  }

let request_of_body body =
  let* fields = Server_json_object_body.fields body in
  let request = `Assoc fields in
  let* _ =
    Fields.object_fields
      ~context:"the request"
      ~required:[ "steps" ]
      ~optional:[ "check_id"; "expected_revision" ]
      request
  in
  let* guard =
    if List.mem_assoc "check_id" fields || List.mem_assoc "expected_revision" fields
    then (
      let* check_id = Fields.required_string_field request "check_id" in
      match Random_id.parse_uuid_v7 check_id with
      | Ok value when String.equal value check_id ->
        let+ expected_revision = Server_model_connection.expected_revision request in
        Pinned { check_id; expected_revision }
      | Ok _ | Error _ -> Error "check_id must be a canonical UUIDv7")
    else Ok Unpinned
  in
  let+ steps = Wire.steps_field request "steps" in
  { steps; guard }
;;

type prepared =
  { settings : settings
  ; wanted : Runtime_schema.order_step list
  ; identity : (string * Yojson.Safe.t) list option
  }

let prepare settings { steps; guard } =
  match guard with
  | Unpinned -> Some { settings; wanted = steps; identity = None }
  | Pinned { check_id; expected_revision } ->
    let module Projection = Runtime_config_projection in
    let revision = Projection.config_source_revision_of_text settings.content in
    if Projection.equal_config_source_revision expected_revision revision
    then (
      let identity =
        [ "check_id", `String check_id
        ; "source_revision", `String (Projection.config_source_revision_to_string revision)
        ]
      in
      Some { settings; wanted = steps; identity = Some identity })
    else None
;;

type silence =
  { code : string
  ; message : string
  ; detail : string option
  ; used_up : bool  (** The account works, and has used up what it may use for now. *)
  }

type answer =
  { model : string option  (** What the service says answered. *)
  ; seconds : float
  }

let seconds_since counter =
  Mtime.Span.(to_float_ns (Mtime_clock.count counter) /. to_float_ns s)
;;

let note_answered ~started_at (runtime : Runtime_instance.t) =
  Runtime_candidate_standing.observe
    ~candidate:(Some runtime.candidate_backpressure)
    ~quota_scope:(Some (Runtime_instance.quota_scope_of_runtime runtime))
    (Answered { started_at = Some started_at })
;;

let silence_of failure =
  { code = Verification.failure_code failure
  ; message = Verification.failure_message failure
  ; detail = Verification.failure_detail failure
  ; used_up = Verification.usage_limit failure
  }
;;

let ask ~env ({ runtime; in_use; account = _ } : Runtime_models_commit.asked_step) =
  (* macOS TMPDIR sits under the /var -> /private/var symlink, and a runtime
     root must be its own realpath, as the runtime-verify command has it. *)
  match Runtime_process_folder.create ~purpose:"model-check" |> Unix.realpath with
  | exception (Unix.Unix_error _ | Sys_error _) ->
    Error
      { code = "check_not_started"
      ; message = "The private folder of the check could not be made."
      ; detail = None
      ; used_up = false
      }
  | private_dir ->
    let started_at = Time_compat.now () in
    let counter = Mtime_clock.counter () in
    let result, seconds =
      Eio.Switch.run (fun sw ->
        Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_dir);
        let result =
          Verification.verify_as_command
            ~env
            ~sw
            ~private_dir
            ~timeout_s:Runtime_verification_contract.default_timeout_s
            ~account_request:Runtime_account_access.Operator_call
            runtime
        in
        result, seconds_since counter)
    in
    (* The account answered, whatever its answer is worth as a check. *)
    if result.response then List.iter (note_answered ~started_at) (runtime :: in_use);
    (match result.failure with
     | None -> Ok { model = result.observed_model; seconds }
     (* A service need not say which model answered. *)
     | Some failure when result.tool_called && failure = Verification.Model_unreported ->
       Ok { model = None; seconds }
     | Some failure -> Error (silence_of failure))
;;

let text_or_null = Option.fold ~none:`Null ~some:(fun text -> `String text)

let usable_key = "usable"

let answered ?(identity = []) ~step ~account outcome : Yojson.Safe.t =
  let usable, said =
    match outcome with
    | Ok { model; seconds } -> true, [ "model", text_or_null model; "seconds", `Float seconds ]
    | Error { code; message; detail; used_up } ->
      used_up, [ "code", `String code; "message", `String message; "detail", text_or_null detail ]
  in
  `Assoc
    ([ "step", `Int step
     ; "account", `String account
     ; "answered", `Bool (Result.is_ok outcome)
     ; usable_key, `Bool usable
     ]
     @ said
     @ identity)
;;

let is_usable answer = Fields.optional_bool_field answer usable_key = Ok (Some true)

let ask_runtime ~env (runtime : Runtime_instance.t) =
  let account = runtime.provider.id in
  answered ~step:0 ~account (ask ~env { Runtime_models_commit.account; runtime; in_use = [] })
;;

let not_asked ~identity ~step refusals : Yojson.Safe.t =
  `Assoc
    ([ "step", `Int step
     ; "account", `Null
     ; "answered", `Bool false
     ; usable_key, `Bool false
     ; "refusals", `List (List.map Wire.step_refusal_to_yojson refusals)
     ]
     @ identity)
;;

let run ~env ~say { settings = { content; config }; wanted = steps; identity } =
  (* A pinned check answers for the connection it actually asks. The live
     registry may already associate the same binding ID with a new connection. *)
  let include_in_use = Option.is_none identity in
  let identity = Option.value identity ~default:[] in
  let runtime_of step wanted =
    (* Each is planned on the whole file; the server's other fibers go on
       between them. *)
    Eio.Fiber.yield ();
    match Runtime_models_commit.runtime_of_step ~include_in_use ~content config wanted with
    | Ok asked -> Either.Right (step, asked)
    | Error (Cannot_be_asked refusals) -> Either.Left (not_asked ~identity ~step refusals)
    | Error (Account_unread { account; why }) ->
      let reason = Runtime_account_fault.unread_to_string why in
      Either.Left
        (answered
           ~identity
           ~step
           ~account
           (Error (silence_of (Verification.Unavailable (Invalid_credential reason)))))
  in
  let unasked, asked = List.partition_map Fun.id (List.mapi runtime_of steps) in
  List.iter say unasked;
  let account_of (_, (asked : Runtime_models_commit.asked_step)) = asked.account in
  let ask_account account =
    List.iter
      (fun ((step, asked) as call) ->
         if String.equal (account_of call) account
         then say (answered ~identity ~step ~account (ask ~env asked)))
      asked
  in
  Eio.Fiber.List.iter ask_account (List.sort_uniq String.compare (List.map account_of asked))
;;
