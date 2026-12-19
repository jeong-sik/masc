module L = Outside_text_laws

let call_network (meta : Keeper_meta_contract.keeper_meta) =
  match meta.sandbox_profile with
  | Keeper_types_profile_sandbox.Docker | Keeper_types_profile_sandbox.Micro_vm ->
    Some meta.network_mode
  | Keeper_types_profile_sandbox.Remote_ssh -> None
;;

let session_dir ~config ~(meta : Keeper_meta_contract.keeper_meta) =
  Filename.concat
    (Keeper_fs.session_store_path config)
    (Keeper_id.Trace_id.to_string meta.runtime.trace_id)
;;

let enter ~config ~meta writers =
  Keeper_session_record.enter ~session_dir:(session_dir ~config ~meta) writers
;;

let record ~config ~meta call_effect =
  match Keeper_tool_effect.writers_before_call call_effect with
  | [] -> Ok ()
  | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) as writers ->
    enter ~config ~meta writers
;;

let before_call ~config ~meta = function
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.Before_call []; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) } ->
    Ok ()
  (* The rows are not read yet. Reading the record now refuses a call whose
     writers could not go on it afterwards. *)
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.At_handler; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) } ->
    enter ~config ~meta []
  | (Keeper_tool_effect.Known
       { writers = Keeper_tool_effect.Before_call ((_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list))
       ; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) }
    | Keeper_tool_effect.Unresolved) as call_effect ->
    enter ~config ~meta (Keeper_tool_effect.writers_before_call call_effect)
;;

let after_call ~config ~meta call_effect ~read_writers =
  match call_effect, read_writers with
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.At_handler; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) }
  , Some writers ->
    enter ~config ~meta writers
  | Keeper_tool_effect.Known
      { writers = Keeper_tool_effect.At_handler; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) }
  , None ->
    enter ~config ~meta [ L.Unknown_writer ]
  | ( ( Keeper_tool_effect.Known
          { writers = Keeper_tool_effect.Before_call (_ : Outside_text_writer.identity list)
          ; effect_kind = (_ : L.effect_kind Keeper_tool_effect.known) }
      | Keeper_tool_effect.Unresolved )
    , (_ : Outside_text_writer.identity list option) ) ->
    Ok ()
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
