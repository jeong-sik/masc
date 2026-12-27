(* See the interface. *)

module R = Login_routes
module Ks = Authz_keeper_state
module Login = Server_setup_account_login
module Conversation = Server_keeper_conversation
module E = Server_preview_keeper_error

open Result.Syntax
let max_message_bytes = 4096
let admission_window_s = 120.0
let ms_per_second = 1000.
let ns_per_second = 1e9
let shape =
  {|Send "keeper_id" and "message" as strings. "expected_conversation_id" may be an id or null.|}
let unexpected_refusal = "The turn was refused for a reason this preview does not expect."

let request_of body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error (_ : string) -> Error (E.Invalid_request shape)
  | `Assoc fields ->
    let invalid = Error (E.Invalid_request shape) in
    let* name, message, expected =
      match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
      | [ "keeper_id", `String name; "message", `String message ] ->
        Ok (name, message, Conversation.Any_current)
      | [ "expected_conversation_id", `Null; "keeper_id", `String name; "message", `String message ] ->
        Ok (name, message, Conversation.Expected_current None)
      | [ "expected_conversation_id", `String id; "keeper_id", `String name; "message", `String message ] ->
        (match Conversation.Conversation_id.of_string id with
         | Ok id -> Ok (name, message, Conversation.Expected_current (Some id))
         | Error (_ : Authz_id.error) -> invalid)
      | _ -> invalid
    in
    if String.length message > max_message_bytes
    then Error (E.Message_too_long { max_bytes = max_message_bytes })
    else if String.equal (String.trim message) ""
    then Error E.Message_blank
    else Ok (name, message, expected)
  | _ -> Error (E.Invalid_request shape)
;;

let keeper_id_of name =
  Auth_preview_keeper.keeper_id_of name |> Result.map_error (fun sentence -> E.Invalid_request sentence)
;;

(* The Keeper of the person, its engine name and the Runtime they gave it,
   with the state it was read in, which the zone can be trusted for. A Keeper
   of another person is answered as one that is not there, as the other Keeper
   routes answer it. *)
let owned_in (person : Login.person) keeper_id =
  match Authz_zone.read person.zone with
  | Error uncertain -> Error (E.Server_unavailable (R.zone_uncertain_message uncertain))
  | Ok trusted ->
    let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
    (match Ks.find state.Authz_state.keepers ~owner:person.user_id keeper_id with
     | Some { Ks.runtime; engine_name; owner = _; policy_id = _; turn_scope = _; readers = _ } ->
       Ok (state, engine_name, runtime)
     | None -> Error E.Unknown_keeper)
;;

let owned person keeper_id =
  Result.map
    (fun ((_ : Authz_state.t), (_ : Authz_types.Engine_name.t), runtime) -> runtime)
    (owned_in person keeper_id)
;;

(* The Runtime the person gave the Keeper, the account that Runtime spends,
   the engine name the Keeper's events carry, and the owner of the Runtime.
   The Runtime owner's namespace is resolved only after
   {!Runtime_account_access.admit} succeeds, so a turn on a deleted owner's
   delegated Runtime receives [403 Turn_refused] rather than [500 Internal]. *)
let assigned_named (person : Login.person) keeper_id =
  let* state, engine_name, runtime = owned_in person keeper_id in
  match runtime with
  | None -> Error E.Keeper_has_no_runtime
  | Some runtime_id ->
    (match Authz_runtime_state.find state.Authz_state.runtimes runtime_id with
     | Some
         { Authz_runtime_state.provider_account_id
         ; owner = runtime_owner
         ; asked = _
         ; self_grant = _
         ; self_effects = _
         } -> Ok (runtime_id, provider_account_id, engine_name, runtime_owner)
     | None ->
       (* The log gives a Keeper only a Runtime it made, and a Runtime it made
          stays. *)
       Log.Server.warn
         "Keeper %s has the Runtime %s, which the log does not have"
         (Authz_types.Keeper_id.to_string keeper_id)
         (Authz_types.Runtime_id.to_string runtime_id);
       Error (E.Internal "The model of this Keeper is not in the log."))
;;

let person_of_runtime_owner (person : Login.person) runtime_owner =
  if Authz_types.User_id.equal runtime_owner person.user_id
  then Ok person
  else (
    match Authz_zone.read person.zone with
    | Error uncertain -> Error (E.Server_unavailable (R.zone_uncertain_message uncertain))
    | Ok trusted ->
      let state = (trusted :> Authz_zone.snapshot).Authz_zone.state in
      (match Authz_principal_state.find_membership state.Authz_state.principals runtime_owner with
       | Some { Authz_principal_state.account_home_namespace; workspace_id = _ } ->
         Ok
           { Login.zone = person.zone
           ; user_id = runtime_owner
           ; namespace = account_home_namespace
           }
       | None ->
         (* The Runtime owner was deleted after [admit] judged the turn. *)
         Error
           (E.Turn_refused
              ("denied: "
               ^ Authz_decision.deny_reason_to_string
                   (Authz_decision.Principal_inactive Authz_decision.Owner)))))
;;

let assigned person keeper_id =
  Result.map
    (fun (runtime_id, provider_account_id, (_ : Authz_types.Engine_name.t), (_ : Authz_types.User_id.t)) ->
       runtime_id, provider_account_id)
    (assigned_named person keeper_id)
;;

let login_error = function
  | Login.Refused (`Bad_request, sentence) -> E.Account_runtime_invalid sentence
  | Login.Refused (`Not_found, sentence) -> E.Unknown_account sentence
  | Login.Refused (`Service_unavailable, sentence) -> E.Server_unavailable sentence
  | Login.Key_unusable reason ->
    E.Key_unusable { reason; sentence = Login.key_unusable_message reason }
;;

let refusal_error (refusal : Runtime_account_access.refusal) =
  let text = Runtime_account_access.refusal_to_string refusal in
  match refusal with
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Denied _)
  | Runtime_account_access.Not_active _
  | Runtime_account_access.Not_the_account_home _
  | Runtime_account_access.Not_the_account_integration _
  | Runtime_account_access.Not_the_account_key _
  | Runtime_account_access.Home_asks_for_environment _ -> E.Turn_refused text
  | Runtime_account_access.Account_key_unusable { provider_account_id = _; reason } ->
    E.Key_unusable { reason; sentence = Login.key_unusable_message reason }
  | Runtime_account_access.Not_the_assigned_runtime _
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.No_authorized_runtime _) ->
    (* The owner gave the Keeper another Runtime after the route read it. *)
    E.Runtime_reassigned text
  | Runtime_account_access.Turn_refused (Authz_keeper_turn.Keeper_not_made _) -> E.Unknown_keeper
  | Runtime_account_access.Zone_uncertain uncertain ->
    (* The zone stopped, or its files came to disagree, after the route read
       the Keeper. *)
    E.Server_unavailable (R.zone_uncertain_message uncertain)
  | Runtime_account_access.Home_unresolved _ ->
    (* The reason can name a path of the server (issue #50018). *)
    Log.Server.warn "A Keeper turn was refused: %s" text;
    E.Server_unavailable "The home of the account could not be spelled."
  | Runtime_account_access.Not_published
  | Runtime_account_access.No_operator
  | Runtime_account_access.No_operator_keeper _
  | Runtime_account_access.Operator_cannot_use_person_home
  | Runtime_account_access.Operator_cannot_use_person_runtime _
  | Runtime_account_access.No_membership _
  | Runtime_account_access.Not_a_declared_home
  | Runtime_account_access.Account_unavailable _
  | Runtime_account_access.Account_unread _
  | Runtime_account_access.Host_account _
  | Runtime_account_access.Runtime_lent
  | Runtime_account_access.Turn_refused Authz_keeper_turn.Not_bootstrapped ->
    (* None of these reaches a turn of the preview:
       - it publishes its access before it listens;
       - a turn is no operator call and no turn of an operator Keeper;
       - [Runtime_lent] answers a guest's turn, and the preview runs the
         owner's Keeper turns;
       - an admission makes the membership;
       - the runtime declares its home;
       - [Account_unavailable] answers a check of a person's own account. A
         turn on such an account is denied by its decision, and comes back
         as [Turn_refused (Denied _)];
       - [Login.person_runtime] makes no runtime of an account that gave
         nothing to start a client with, and says why itself;
       - the preview starts no host client;
       - its access is multi-account, and not a single user after Off;
       - the zone opened on a bootstrapped log. *)
    Log.Server.warn "A Keeper turn was refused: %s" text;
    E.Internal unexpected_refusal
;;

(* The detail of a failure can name a path of the server (issue #50018), so
   it goes to the log and the answer is one of the fixed sentences. *)
let logged ~keeper_id detail =
  Log.Server.warn "Keeper %s turn failed: %s" (Authz_types.Keeper_id.to_string keeper_id) detail
;;

(* A turn that ended on a status of the provider says [Key_refused] when the
   status is the refusal of the key the account runs on (RFC
   a-persons-api-key-is-their-own-provider-account 3.5). Every other status
   is a turn without an answer, as it is on an account of a login. *)
let claude_failure ~account : Runtime_claude_error.error -> Conversation.failure = function
  | Runtime_claude_error.Subscription_required _ -> Conversation.Not_signed_in
  | Runtime_claude_error.Quota_blocked _ -> Conversation.No_quota
  | Runtime_claude_error.Timeout _ -> Conversation.Silent
  | Runtime_claude_error.Spawn_refused _ -> Conversation.Not_started
  | Runtime_claude_error.Invalid_config _ -> Conversation.Configuration_refused
  | Runtime_claude_error.Turn_failed_with_observation
      { api_error_status
      ; api_error_cause = (_ : Runtime_claude_turn.api_error_cause option)
      ; detail = (_ : string)
      ; tool_effect_attempted = (_ : bool)
      ; response_emitted = (_ : bool)
      }
  | Runtime_claude_error.Startup_refused
      { api_error_status
      ; reason = (_ : Runtime_claude_error.startup_failure_reason)
      ; detail = (_ : string)
      } ->
    if Runtime_claude_account.key_refused account ~api_error_status
    then Conversation.Key_refused
    else Conversation.No_answer
  | Runtime_claude_error.Protocol_error _
  | Runtime_claude_error.Unsupported_control_request _
  | Runtime_claude_error.Turn_transport_interrupted _
  | Runtime_claude_error.Context_window_exceeded _
  | Runtime_claude_error.Turn_failed _
  | Runtime_claude_error.Stopped_by_host _
  | Runtime_claude_error.Process_exited _
  | Runtime_claude_error.Unhandled_exception _ -> Conversation.No_answer
;;

(* The detail of a record failure can name a path of the server, so it goes
   to the log as the detail of a client failure does. *)
let record_error ~keeper_id (failure : Conversation.error) =
  logged ~keeper_id (Conversation.error_to_string failure);
  E.of_record_error failure
;;

(* A spent subscription reaches Codex as a refused turn that names
   usageLimitExceeded or sessionBudgetExceeded, so it is read before the
   kind of the failure. *)
let codex_failure (failure : Runtime_codex_error.error) : Conversation.failure =
  if Runtime_codex_error.refused_for_spent_usage failure
  then Conversation.No_quota
  else (
    match failure with
    | Runtime_codex_error.Subscription_required _ -> Conversation.Not_signed_in
    | Runtime_codex_error.Timeout _ -> Conversation.Silent
    | Runtime_codex_error.Spawn_refused _ -> Conversation.Not_started
    | Runtime_codex_error.Invalid_config _
    | Runtime_codex_error.Thread_not_isolated ->
      Conversation.Configuration_refused
    | Runtime_codex_error.Reasoning_effort_admission_failed _
    | Runtime_codex_error.Turn_input_write_failed _
    | Runtime_codex_error.Protocol_error _
    | Runtime_codex_error.Rpc_error _
    | Runtime_codex_error.Account_read_failed _
    | Runtime_codex_error.Unsupported_server_request _
    | Runtime_codex_error.Context_window_exceeded _
    | Runtime_codex_error.Turn_failed _
    | Runtime_codex_error.Stopped_by_host _
    | Runtime_codex_error.Turn_interrupted
    | Runtime_codex_error.Runtime_shutting_down
    | Runtime_codex_error.Process_exited _ -> Conversation.No_answer)
;;

let client_mgr clock =
  Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:Process_eio.child_exit_grace_seconds
;;

(* macOS TMPDIR sits under the /var -> /private/var symlink, and the client
   gets the real path as its directory, as a verification does. The
   directory is removed after the turn. *)
let in_private_dir ~env turn =
  match Runtime_process_folder.create ~purpose:"keeper-turn" |> Unix.realpath with
  | exception (Unix.Unix_error _ | Sys_error _) ->
    Error (E.Server_unavailable "The private turn directory could not be made.")
  | private_dir ->
    Eio.Switch.run (fun sw ->
      Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree private_dir);
      let clock = Eio.Stdenv.clock env in
      turn ~mgr:(client_mgr clock) ~clock ~cwd:Eio.Path.(Eio.Stdenv.fs env / private_dir))
;;

(* A multi-account process runs a model turn only without native tools (plan
   D3c), so the posture is judged before the client starts. The refusal names
   no path, so the answer carries it. *)
let native_error posture =
  match Runtime_account_access.authorize_native posture with
  | Ok () -> Ok ()
  | Error (Runtime_account_access.Native_tools_reach_other_homes _ as refusal) ->
    Error (E.Native_tools_refused (Runtime_account_access.native_refusal_to_string refusal))
  | Error
      (( Runtime_account_access.Native_unpublished
       | Runtime_account_access.Native_tools_reach_person_homes _
       | Runtime_account_access.Person_homes_unread _ ) as refusal) ->
    (* The preview publishes its access before it listens, and it is a
       multi-account process: the two refusals of a single user do not occur. *)
    Log.Server.warn
      "A Keeper turn was refused: %s"
      (Runtime_account_access.native_refusal_to_string refusal);
    Error (E.Internal unexpected_refusal)
;;

type recording =
  { conversation_id : Conversation.Conversation_id.t
  ; turn_id : Conversation.Turn_id.t
  ; continued : bool
  }

type answered =
  { model : string
  ; text : string
  ; recording : recording option  (** A Codex turn has none. *)
  }

(* The turn of a conversation (plan S1b-3). The conversation of the Keeper is
   found or started, and it stays on the account it began on: the vendor
   session lies in the home of that account. The client starts in the
   directory of the conversation and resumes the session of its last answered
   turn. The [asked] row is written before the client starts, and the turn
   ends in an [answered] or a [failed] row.

   A conversation the person began to delete is not the current one, so the
   turn starts another (plan S1b-3c). The turn runs inside the call of its
   account, and so does a deletion of a conversation that began on it, so a
   deletion does not begin between this judgment and the end of the turn. *)
let call_claude
      ~env
      ~keeper_id
      ~engine_name
      ~instructions
      ~runtime
      ~(execution : Runtime_execution.claude_code)
      ~account
      ~records
      ~deleted
      ~provider_account_id
      ~expected
      ~message
  =
  let clock = Eio.Stdenv.clock env in
  let now_ms () = Int.of_float (Eio.Time.now clock *. ms_per_second) in
  let draw = Auth.generate_token in
  let recorded result = Result.map_error (record_error ~keeper_id) result in
  (* A person's account is not asked for a model whose window the client cannot
     take ([Runtime_person_template.question]). *)
  let* autocompact_window =
    Runtime_claude_command.autocompact_window (Runtime_instance.max_context_of_runtime runtime)
    |> Result.map_error (fun detail -> E.Account_runtime_invalid detail)
  in
  let* conversation =
    Conversation.current_or_start records keeper_id provider_account_id ~expected ~deleted ~draw ~now_ms
    |> Result.map_error (function
      | Conversation.Current_changed -> E.Conversation_changed
      | Conversation.Current_record_failed error -> record_error ~keeper_id error)
  in
  let* () =
    if
      Authz_types.Provider_account_id.equal
        conversation.Conversation.provider_account_id
        provider_account_id
    then Ok ()
    else Error E.Conversation_on_other_subscription
  in
  let* turn = Conversation.open_turn records conversation |> recorded in
  let cwd = Conversation.cwd turn in
  let config =
    { (Runtime_claude_command.default_config ~cwd) with
      cli_path = execution.cli_path
    ; model = execution.model
    ; system_prompt = Some (Runtime_claude_command.Append_for_turn instructions)
    ; admission_timeout_s = Float.min admission_window_s execution.timeout_s
    ; autocompact_window = Some autocompact_window
    }
  in
  let* () = native_error config.native in
  let session_mode =
    match Conversation.session_id turn with
    | None -> Runtime_claude_turn.Start
    | Some session_id -> Runtime_claude_turn.Resume { session_id }
  in
  let* asked = Conversation.ask turn ~message ~draw ~now_ms |> recorded in
  (* The owner's other screens read the rows as they are written, and the
     answer as it streams; both events are about this Keeper, so the hub and
     the account observer stream give them to its readers alone. *)
  let row_written () =
    Keeper_chat_broadcast.chat_appended
      ~keeper_name:(Authz_types.Engine_name.to_string engine_name)
      ()
  in
  row_written ();
  let mono_clock = Eio.Stdenv.mono_clock env in
  let progress =
    Server_preview_keeper_turn_progress.start
      ~engine_name
      ~wall:(fun () -> Eio.Time.now clock)
      ~elapsed_s:(fun () ->
        Int64.to_float (Mtime.to_uint64_ns (Eio.Time.Mono.now mono_clock)) /. ns_per_second)
  in
  match
    Runtime_claude_code.run_turn
      ~mgr:(client_mgr clock)
      ~clock
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / cwd)
      ~account
      ?reasoning_effort:
        (Option.map
           Runtime_claude_command.cli_admitted_reasoning_effort
           runtime.Runtime_instance.model.reasoning_effort)
      ~session_mode
      ~on_stream_event:(Server_preview_keeper_turn_progress.observe progress)
      config
      ~prompt:message
      ~images:[]
  with
  | exception exn ->
    (* No row ends this turn, so its owner's screens hear that it failed. *)
    let backtrace = Printexc.get_raw_backtrace () in
    Server_preview_keeper_turn_progress.failed progress;
    Printexc.raise_with_backtrace exn backtrace
  | Ok (answer : Runtime_claude_turn.turn_result) ->
    (* The next turn resumes the session this row names, so an answer that is
       not recorded is not given as the answer of the conversation. *)
    (match
       Conversation.answered
         asked
         ~text:answer.text
         ~model:answer.model
         ~session_id:answer.session_id
         ~now_ms
     with
     | Ok () ->
       row_written ();
       Ok
         { model = answer.model
         ; text = answer.text
         ; recording =
             Some
               { conversation_id = conversation.Conversation.conversation_id
               ; turn_id = Conversation.asked_turn_id asked
               ; continued = answer.resumed
               }
         }
     | Error failure ->
       logged ~keeper_id (Conversation.error_to_string failure);
       Server_preview_keeper_turn_progress.failed progress;
       Error E.Answer_unrecorded)
  | Error failure ->
    logged ~keeper_id (Runtime_claude_error.error_to_string failure);
    let kind = claude_failure ~account failure in
    (* A [failed] row that is not written leaves the turn with its [asked]
       row alone, which reads as a turn with no recorded answer. *)
    (match Conversation.failed asked kind ~now_ms with
     | Ok () -> row_written ()
     | Error failure ->
       logged ~keeper_id (Conversation.error_to_string failure);
       Server_preview_keeper_turn_progress.failed progress);
    Error (E.of_failure kind ~silent_after_s:config.admission_timeout_s ~in_conversation:true)
;;

(* An ephemeral thread: Codex writes no rollout and no history for it, as
   the turn writes nothing to the log. The posture is the default of the
   client (Native_read), so the multi-account preview refuses the turn before
   Codex starts (plan D3c). *)
let call_codex
      ~env
      ~keeper_id
      ~runtime
      ~(execution : Runtime_execution.codex_app_server)
      ~account
      ~message
  =
  in_private_dir ~env (fun ~mgr ~clock ~cwd ->
    let config =
      { (Runtime_codex_config.default_config ()) with
        cli_path = execution.cli_path
      ; model = execution.model
      ; context_window = Some (Runtime_instance.max_context_of_runtime runtime)
      ; admission_timeout_s = Float.min admission_window_s execution.timeout_s
      }
    in
    let* () = native_error config.native in
    Runtime_codex_app_server.run_turn
      ~thread:Runtime_codex_config.Ephemeral
      ?reasoning_effort:runtime.Runtime_instance.model.reasoning_effort
      ~mgr
      ~clock
      ~cwd
      ~account
      config
      ~prompt:message
      ~images:[]
    |> Result.map (fun (turn : Runtime_codex_turn.turn_result) ->
      { model = turn.model; text = turn.text; recording = None })
    |> Result.map_error (fun failure ->
      logged ~keeper_id (Runtime_codex_error.error_to_string failure);
      E.of_failure (codex_failure failure) ~silent_after_s:config.admission_timeout_s
        ~in_conversation:false))
;;

let run ~env ~(person : Login.person) ~pat ~base_path ~body =
  let answer =
    let* name, message, expected = request_of body in
    let* keeper_id = keeper_id_of name in
    let* runtime_id, provider_account_id, engine_name, runtime_owner =
      assigned_named person keeper_id
    in
    let request =
      Runtime_account_access.Keeper_turn
        { owner = person.user_id
        ; keeper_id
        ; channel = Authz_types.Channel.Direct
        ; stored_scope = Authz_types.Authorization_scope.all
        ; pat
        ; runtime_id = Authz_types.Runtime_id.to_string runtime_id
        }
    in
    (* A turn the log refuses takes no call of the account, and is not told
       whether one runs: the scope of a token is judged here, before the
       call. *)
    let* () = Runtime_account_access.admit request |> Result.map_error refusal_error in
    (* The runtime is made and the turn is judged again inside the call of
       the account: its key is read there, and the removal of an account
       takes the same call before it removes the key (RFC
       a-persons-api-key-is-their-own-provider-account 3.6). *)
    let* prepared_runtime_id, { model; text; recording } =
      Runtime_account_call.one_call_of
        provider_account_id
        ~busy:(E.Account_call_running E.Runtime_account)
        (fun in_call ->
           (* A recorded Runtime keeps its id, so [prepared.runtime_id] is
              [runtime_id], the one of [request]. *)
           let* runtime_owner_person = person_of_runtime_owner person runtime_owner in
           let* prepared =
             Login.person_runtime
               in_call
               runtime_owner_person
               ~base_path
               (Login.Recorded runtime_id)
             |> Result.map_error login_error
           in
           let authorize account =
             Runtime_account_access.authorize request account |> Result.map_error refusal_error
           in
           let* answer =
             match prepared.Login.runtime.Runtime_instance.execution with
             | Runtime_execution.Claude_code execution ->
               let* account = authorize execution.account_home in
               (* The owner's log record names the definition. Read it before
                  opening a conversation or recording the user's message. *)
               let* instructions =
                 Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                   Person_keeper_declaration.instructions ~base_path ~engine_name)
                 |> Result.map_error (fun failure ->
                   logged ~keeper_id (Person_keeper_declaration.error_message failure);
                   E.Server_unavailable
                     "The Keeper's instructions could not be read. If creation was interrupted, \
                      call masc_my_keeper_create again with the same name, instructions and \
                      activation mode. Ask an operator to check an unreadable definition.")
               in
               call_claude
                 ~env
                 ~keeper_id
                 ~engine_name
                 ~instructions
                 ~runtime:prepared.Login.runtime
                 ~execution
                 ~account
                 ~records:(Conversation.root ~base_path ~namespace:person.namespace)
                 ~deleted:(Server_keeper_conversation_purge.deletion_began person)
                 ~provider_account_id
                 ~expected
                 ~message
             | Runtime_execution.Codex_app_server execution ->
               let* account = authorize execution.account_home in
               call_codex ~env ~keeper_id ~runtime:prepared.Login.runtime ~execution ~account ~message
             | Runtime_execution.Acp _
             | Runtime_execution.Agent_core _ -> Error E.Runtime_not_supported
           in
           Ok (prepared.Login.runtime_id, answer))
    in
    Ok
      (R.json
         R.Ok_200
         ([ "keeper_id", `String (Authz_types.Keeper_id.to_string keeper_id)
          ; "runtime_id", `String (Authz_types.Runtime_id.to_string prepared_runtime_id)
          ; "model", `String model
          ; "text", `String text
          ]
          @
          match recording with
          | Some { conversation_id; turn_id; continued } ->
            [ ( "conversation_id"
              , `String (Conversation.Conversation_id.to_string conversation_id) )
            ; "turn_id", `String (Conversation.Turn_id.to_string turn_id)
            ; "continued", `Bool continued
            ]
          | None -> []))
  in
  Result.fold ~ok:Fun.id ~error:E.answer answer
;;
