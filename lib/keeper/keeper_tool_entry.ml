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

let record ~config ~meta call_effect =
  match Keeper_tool_effect.writers_before_call call_effect with
  | [] -> Ok ()
  | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) as writers ->
    Keeper_session_record.enter ~session_dir:(session_dir ~config ~meta) writers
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
