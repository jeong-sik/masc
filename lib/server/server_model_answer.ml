module Connection = Server_model_connection
module Refusal = Server_refusal
module Wire = Runtime_models_wire

type fields = (string * Yojson.Safe.t) list

(* --- A save that landed --- *)

(* The folder of the key files serves every workspace of the computer, and
   another one may use the key: its file stays, and the answer names the
   account. Each screen says it in its own language. *)
let keys_left ~before ~after =
  let files (config : Runtime_schema.config) =
    List.filter_map
      (fun (account : Runtime_schema.provider) ->
         match account.credentials, Runtime_schema.service_of_provider account with
         | Some (File path), (Claude_code | Http _) -> Some (path, account.display_name)
         (* The file of an ACP client is the login it keeps for itself, and
            Codex takes none. *)
         | Some (File _), (Codex | Acp _) | (Some (Env _ | Inline _) | None), _ -> None)
      config.providers
  in
  let kept = files after in
  List.filter (fun (path, _) -> not (List.mem_assoc path kept)) (files before) |> List.map snd
;;

(* What the save left behind the file. The write itself has landed. *)
let left_behind
      ({ receipt; unapplied; comments_lost; before = _; after = _; undo = _ } : Runtime_models_commit.models_edit)
  =
  let comments =
    if comments_lost
    then
      [ "Comments inside the settings that were rewritten are gone from the file. Taking the \
         change back does not bring them back."
      ]
    else []
  in
  let disk =
    match receipt.durability with
    | Durable -> []
    | Durability_unconfirmed { detail } -> [ "The disk did not confirm the write: " ^ detail ]
  in
  let locks =
    List.map
      (function
        | Runtime_config_projection.Config_lock_release_unconfirmed detail ->
          "The lock on the file may still be held: " ^ detail)
      receipt.lock_warnings
  in
  comments @ disk @ locks @ unapplied
;;

let saved ~warnings (edit : Runtime_models_commit.models_edit) =
  [ "ok", `Bool true
  ; ( "revision"
    , `String
        (Runtime_config_projection.config_source_revision_to_string edit.receipt.observation.source_revision) )
  ; ( "undo"
    , Option.fold
        ~none:`Null
        ~some:(fun changes -> `List (List.map Wire.change_to_yojson changes))
        edit.undo )
  ; "keys_left", Json_encode.string_list (keys_left ~before:edit.before ~after:edit.after)
  ; "warnings", Json_encode.string_list (left_behind edit @ warnings)
  ]
;;

let places_calling (account : Runtime_schema.provider) (config : Runtime_schema.config) =
  let calls_it place ({ calls; step = _; start = _ } : Runtime_schema.answered_step) =
    List.exists
      (fun (call : Runtime_schema.step_call) ->
         String.equal call.account account.id
         && (match place with
             | Runtime_schema.Seat seat ->
               Runtime_schema.shows_seat_call config.media seat
                 ~enabled:account.enabled ~runtime_id:call.runtime_id
             | Order _ | Job _ -> true))
      calls
  in
  List.filter_map
    (fun (place, steps) -> if List.exists (calls_it place) steps then Some place else None)
    (Runtime_schema.steps_by_place config)
;;

let flag value = `Bool value

let said_of_model ({ id; context; tools; _ } : Runtime_model_discovery.model) : fields =
  [ "model", `String id
  ; "window", Json_encode.option (fun tokens -> `Int tokens) context
  ; "takes_tools", Json_encode.option flag tools
  ]
;;

let listed models : Yojson.Safe.t =
  `List (List.map (fun model -> `Assoc (said_of_model model)) models)
;;

let listed_by_account models : Yojson.Safe.t =
  let level effort = `String (Llm_provider.Reasoning_effort.to_string effort) in
  let model
        ((model : Runtime_model_discovery.model), ({ efforts; switch } : Runtime_model_thinking.t))
    : Yojson.Safe.t
    =
    `Assoc
      (said_of_model model
       @ [ "takes_images", Json_encode.option flag model.supports_image_input
         ; ( "efforts"
           , Json_encode.option
               (fun levels -> `List (List.map level levels))
               (Runtime_model_thinking.offered efforts) )
         ; "thinking_switch", `Bool switch
         ])
  in
  `List (List.map model models)
;;

let connected (request : Connection.request) (edit : Runtime_models_commit.models_edit) accounts =
  let identity =
    match request.connection_id with
    | None -> []
    | Some id ->
      [ "connection_id", `String id
      ; ( "expected_revision"
        , `String (Runtime_config_projection.config_source_revision_to_string request.expected_revision) )
      ]
  in
  let account ({ account; models = _ } : Connection.connected) =
    ("account", `String account.id) :: Wire.places_fields (places_calling account edit.after)
  in
  identity @
  match request.wanted with
  | One _ -> List.concat_map account accounts
  | Several _ ->
    let with_models (connected : Connection.connected) : Yojson.Safe.t =
      `Assoc
        (account connected
         @ [ "models", Option.fold ~none:`Null ~some:listed connected.models ])
    in
    [ "accounts", `List (List.map with_models accounts) ]
;;

(* --- A save that did not --- *)

let unread message = Refusal.make Refusal.Code.Invalid_request message

let settings_refused refusals message =
  Refusal.make
    ~fields:[ "refusals", `List refusals ]
    (Refusal.Code.Runtime_config Model_settings_refused)
    message
;;

let revision_conflict =
  Refusal.make
    ~status:`Conflict
    Refusal.Code.Revision_conflict
    "runtime.toml changed since it was read; read the model settings again"
;;

let not_saved : Runtime_models_commit.models_edit_error -> Refusal.t = function
  | Models_refused refusals ->
    settings_refused
      (List.map Wire.refusal_to_yojson refusals)
      (String.concat "; " (List.map Wire.refusal_text refusals))
  | Models_source_conflict _ -> revision_conflict
  | Models_edit_failed detail -> Refusal.message_only ~status:`Bad_request detail
;;

let not_connected : Connection.failure -> Refusal.t = function
  | Not_saved error -> not_saved error
  | Refused refusal ->
    let because ?(fields = []) code message =
      settings_refused [ `Assoc (("code", `String code) :: fields) ] message
    in
    let absent what = because "not_on_this_computer" ~fields:[ "missing", `String what ] in
    (match refusal with
     | Login_not_finished -> because "login_not_finished" "the login has not signed anybody in"
     | Not_on_this_computer what ->
       absent what (Printf.sprintf "%s is not on this computer" what)
     | Variable_unset name ->
       absent
         name
         (Printf.sprintf
            "%s is not set where MASC runs; a server has the environment it was started with"
            name)
     | Not_a_key -> because "not_a_key" "a key is one line of text"
     | Key_refused -> because "key_refused" "the server asks for a key, or does not take this one"
     | Not_a_model_server detail ->
       because "not_a_model_server" ~fields:[ "detail", `String detail ] detail
     | Unfit detail -> Refusal.make Refusal.Code.Invalid_request detail
     | Unavailable detail -> Refusal.make Refusal.Code.Service_unavailable detail)
;;
