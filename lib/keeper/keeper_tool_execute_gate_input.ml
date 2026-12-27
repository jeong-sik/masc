(* [sandbox_target] names an SSH route by its host alone, and one host can
   carry several accounts, each declared as its own endpoint. The declaration
   says which account and which root the approval was granted for, as the
   write Gate's input does ([Keeper_tool_filesystem_runtime_write_gate]). A
   route that is not SSH adds nothing, so its input is what it was. *)
let ssh_endpoint_fields = function
  | None -> []
  | Some (endpoint : Exec_ssh_endpoint.t) ->
    [ ( "endpoint"
      , `Assoc
          [ "name", `String endpoint.name
          ; "config_toml", `String (Exec_ssh_endpoint.to_toml endpoint)
          ] )
    ]
;;

(* What the command reads is part of what it does: [sh] and [python3 -] run
   their input. The call names those bytes by hash alone, so the request
   carries the store's own reference to them: whoever judges it reads how many
   there are and how they begin and end, and the blob sweep keeps them while
   the request waits. *)
let stdin_fields = function
  | None -> []
  | Some reference -> [ "stdin", Tool_output.normalized_artifact_ref_to_json reference ]
;;

(* The resolved [cwd] is upserted into the wrapped arguments as well as the
   envelope: replay hands back [input] verbatim, so the arguments alone must
   name the directory the operator approved (#26143). *)
let make ~input ~stdin ~cwd ~sandbox_profile ~sandbox_target ~ssh_endpoint ~network_mode =
  `Assoc
    ([ "schema", `String "masc.keeper_gate.request.v1"
     ; "input", Keeper_tool_execute_input.assoc_upsert "cwd" (`String cwd) input
     ; "cwd", `String cwd
     ; "sandbox_profile", `String sandbox_profile
     ; "sandbox_target", `String sandbox_target
     ; ( "network_mode"
       , `String (Keeper_types_profile_sandbox.network_mode_to_string network_mode) )
     ]
     @ stdin_fields stdin
     @ ssh_endpoint_fields ssh_endpoint)
;;

let replay_args input =
  match input with
  | `Assoc fields ->
    (match List.assoc_opt "input" fields with
     | Some args -> Ok args
     | None -> Error "approved Gate input has no input")
  | _ -> Error "approved Gate input is not an object"
;;
