module L = Outside_text_laws

let place ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  Keeper_session_record.place ~base_path:config.Workspace.base_path ~keeper_name:meta.name
;;

let enter ~config ~meta writers =
  Keeper_session_record.enter (place ~config ~meta) writers
;;

let record ~config ~meta call_effect =
  match Keeper_tool_effect.writers_before_call call_effect with
  | [] -> Ok ()
  | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) as writers ->
    enter ~config ~meta writers
;;

(* Whether the call waits for its handler to name the writers of the rows it
   read. Only a read waits: if its writers then cannot be recorded, its result
   is withheld, and a read the model repeats changes nothing. A call with any
   other effect records [{Unknown}] before it runs (RFC §3.3). *)
let names_writers_after = function
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.At_handler
      ; effect_kind = Keeper_tool_effect.Before_call L.Within
      } ->
    true
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.At_handler
      ; effect_kind =
          ( Keeper_tool_effect.Before_call
              ( L.Answers_here | L.Posts_elsewhere | L.Hands_off | L.Persists
              | L.Writes_outside | L.Sends_to_network | L.Runs_code )
          | Keeper_tool_effect.At_handler )
      }
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.Before_call (_ : Outside_text_writer.identity list)
      ; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known)
      }
  | Keeper_tool_effect.Unresolved ->
    false
;;

(* A read that waits reads the record now, so a call whose writers could not
   go on it afterwards does not run. *)
let before_call ~config ~meta call_effect =
  if names_writers_after call_effect
  then enter ~config ~meta []
  else record ~config ~meta call_effect
;;

let after_call ~config ~meta call_effect ~read_writers =
  if names_writers_after call_effect
  then (
    match read_writers with
    | Some writers -> enter ~config ~meta writers
    | None -> enter ~config ~meta [ L.Unknown_writer ])
  else Ok ()
;;

let withheld detail =
  "The call ran, and its result is withheld: the session record could not take the \
   writers of the rows it read. "
  ^ detail
;;

let refusal detail =
  "Nothing ran: the session record could not take the writers of this call's result. "
  ^ detail
;;

let recorded_tool ~config ~meta call_effect tool =
  Agent_core.Tool.map_handler
    (fun handler env input ->
       match record ~config ~meta call_effect with
       | Ok () -> handler env input
       | Error detail ->
         Error
           { Agent_core.Types.message = refusal detail
           ; recoverable = false
           ; error_class = Some Agent_core.Types.Deterministic
           })
    tool
;;

let native_writers ~declared_servers posture =
  match posture, declared_servers with
  | Runtime_native_tools.Native_none, false -> []
  | Runtime_native_tools.Native_none, true
  | (Runtime_native_tools.Native_read | Runtime_native_tools.Native_full), (true | false) ->
    [ L.Unknown_writer ]
;;

let record_native_reads ~base_path ~keeper_name ~input_source ~declared_servers posture =
  match native_writers ~declared_servers posture, Keeper_request_source.trace_id input_source with
  | [], (Some (_ : string) | None) -> Ok ()
  (* A sessionless input keeps no history, so it has no record to add to.
     Every sessionless turn runs at [Native_none] with no declared server. *)
  | _ :: _, None -> Ok ()
  | (_ :: _ as writers), Some (_ : string) ->
    Keeper_session_record.enter (Keeper_session_record.place ~base_path ~keeper_name) writers
    |> Result.map_error
         (Keeper_internal_error.guidance_preparation_unavailable ~field:"session_record")
;;

let record_turn_writers
      ~keeper_turn_id ~config ~(meta : Keeper_meta_contract.keeper_meta) ~made_in writers =
  Keeper_session_record.enter_turn (place ~config ~meta) ~trace_id:meta.runtime.trace_id
    ~number:keeper_turn_id ~made_in writers
  |> Result.map_error
       (Keeper_internal_error.guidance_preparation_unavailable ~field:"session_record")
;;

let record_continuation_writers
      ~config ~(meta : Keeper_meta_contract.keeper_meta) ~made_in writers =
  Keeper_session_record.enter_continuation (place ~config ~meta) ~trace_id:meta.runtime.trace_id
    ~made_in writers
  |> Result.map_error
       (Keeper_internal_error.guidance_preparation_unavailable ~field:"session_record")
;;

let record_input_writers ~config ~meta writers =
  match writers with
  | [] -> Ok ()
  | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) ->
    Keeper_session_record.enter (place ~config ~meta) writers
    |> Result.map_error
         (Keeper_internal_error.guidance_preparation_unavailable ~field:"session_record")
;;
