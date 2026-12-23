let exchanges ~session_id count =
  let message ~metadata role text : Agent_core.Types.message =
    { origin = Agent_core.Types.Conversation
    ; role
    ; content = [ Agent_core.Types.Text text ]
    ; name = None
    ; tool_call_id = None
    ; metadata
    }
  in
  List.init count succ
  |> List.concat_map (fun turn ->
    [ message
        Agent_core.Types.User
        (Printf.sprintf "saved question %d" turn)
        ~metadata:
          [ ( Masc.Keeper_turn_ref_metadata.canonical_key
            , `String (Printf.sprintf "%s#%d" session_id turn) )
          ]
    ; message Agent_core.Types.Assistant (Printf.sprintf "saved answer %d" turn) ~metadata:[]
    ])
;;

let checkpoint ~keeper_name ~session_id ~turn_count messages : Agent_core.Checkpoint.t =
  { provider_binding = None
  ; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id
  ; agent_name = keeper_name
  ; model = "closed-turns-fixture"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count
  ; created_at = 1000.
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }
;;

let save ~keeper_name ~session_dir ~session_id messages closings =
  List.iteri
    (fun index closed ->
       match
         Masc.Keeper_checkpoint_store.save_agent_core_for_keeper
           ~keeper_name
           ~session_dir
           ~history_retained:0
           ~boundary:Agent_core.Checkpoint_objects.Turn_closes
           (checkpoint ~keeper_name ~session_id ~turn_count:(index + 1) (List.take closed messages))
       with
       | Ok (Masc.Keeper_checkpoint_store.Saved _) -> ()
       | Ok (Masc.Keeper_checkpoint_store.Stale_noop _) ->
         failwith (Printf.sprintf "the turn that closes after message %d was stale" closed)
       | Error detail ->
         failwith (Printf.sprintf "the turn that closes after message %d: %s" closed detail))
    closings
;;
