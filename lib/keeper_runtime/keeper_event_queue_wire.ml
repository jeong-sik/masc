open Keeper_event_stimulus

let board_stimulus_kind_to_string = function
  | Post_created -> "post_created"
  | Post_updated _ -> "post_updated"
  | Comment_added _ -> "comment_added"
  | Reaction_changed _ -> "reaction_changed"
  | Vote_cast _ -> "vote_cast"

let board_stimulus_kind_of_string = function
  | "post_created" -> Ok Post_created
  | "post_updated" -> Error "post_updated board stimulus requires content_updated_at"
  | "comment_added" -> Error "comment_added board stimulus requires exact comment identity"
  | "reaction_changed" ->
    Error "reaction_changed board stimulus requires reaction payload fields"
  | "vote_cast" -> Error "vote_cast board stimulus requires vote payload fields"
  | value -> Error (Printf.sprintf "unknown board stimulus kind: %s" value)

let board_reaction_target_type_to_string = function
  | Reaction_post -> "post"
  | Reaction_comment -> "comment"

let board_reaction_target_type_of_string = function
  | "post" -> Ok Reaction_post
  | "comment" -> Ok Reaction_comment
  | value -> Error (Printf.sprintf "unknown board reaction target type: %s" value)

let board_vote_target_fields = function
  | Vote_on_post post_id ->
    [ "vote_target_kind", `String "post"; "vote_target_id", `String post_id ]
  | Vote_on_comment comment_id ->
    [ "vote_target_kind", `String "comment"; "vote_target_id", `String comment_id ]

let board_vote_target_of_strings ~kind ~target_id =
  match kind with
  | "post" -> Ok (Vote_on_post target_id)
  | "comment" -> Ok (Vote_on_comment target_id)
  | value -> Error (Printf.sprintf "unknown board vote target kind: %s" value)

let board_vote_direction_to_string = function
  | Vote_up -> "up"
  | Vote_down -> "down"

let board_vote_direction_of_string = function
  | "up" -> Ok Vote_up
  | "down" -> Ok Vote_down
  | value -> Error (Printf.sprintf "unknown board vote direction: %s" value)

let board_attention_admission_to_string = function
  | Judged_relevant -> "judged_relevant"
  | Judgment_failed -> "judgment_failed"

let board_attention_admission_of_string = function
  | "judged_relevant" -> Ok Judged_relevant
  | "judgment_failed" -> Ok Judgment_failed
  | value -> Error (Printf.sprintf "unknown Board attention admission: %s" value)

let option_json f = function
  | Some value -> f value
  | None -> `Null

open Result.Syntax

let board_reaction_change_fields (reaction : board_reaction_change) =
  [ "reaction_target_type", `String (board_reaction_target_type_to_string reaction.target_type)
  ; "reaction_target_id", `String reaction.target_id
  ; "reaction_user_id", `String reaction.user_id
  ; "reaction_emoji", `String reaction.emoji
  ; "reaction_active", `Bool reaction.reacted
  ]

let board_vote_change_fields (vote : board_vote_change) =
  board_vote_target_fields vote.target
  @ [ "vote_target_author", `String vote.target_author
    ; "vote_voter", `String vote.voter
    ; "vote_direction", `String (board_vote_direction_to_string vote.direction)
    ]

let board_audience_to_yojson = function
  | Audience_targets targets ->
    `Assoc
      [ "kind", `String "targets"
      ; "targets", `List (List.map (fun target -> `String target) targets)
      ]
  | Audience_broadcast -> `Assoc [ "kind", `String "broadcast" ]
  | Audience_thread_participants -> `Assoc [ "kind", `String "thread_participants" ]
  | Audience_discoverable -> `Assoc [ "kind", `String "discoverable" ]
;;

let board_audience_of_yojson ~context json =
  match json with
  | `Assoc fields ->
    (match List.sort (fun (left, _) (right, _) -> String.compare left right) fields with
     | [ "kind", `String "targets"; "targets", `List values ] ->
       let rec parse acc = function
         | [] ->
           (match List.rev acc with
            | [] -> Error (context ^ ".audience.targets must not be empty")
            | _ :: _ as targets -> Ok (Audience_targets targets))
         | `String value :: rest ->
           if String.trim value = ""
           then Error (context ^ ".audience.targets must not be empty")
           else parse (value :: acc) rest
         | _ :: _ -> Error (context ^ ".audience.targets must be strings")
       in
       parse [] values
     | [ "kind", `String "broadcast" ] -> Ok Audience_broadcast
     | [ "kind", `String "thread_participants" ] -> Ok Audience_thread_participants
     | [ "kind", `String "discoverable" ] -> Ok Audience_discoverable
     | _ -> Error (context ^ ".audience has unknown shape"))
  | _ -> Error (context ^ ".audience must be an object")
;;

let board_stimulus_fields board =
  [ "board_kind", `String (board_stimulus_kind_to_string board.kind)
  ; "author", `String board.author
  ; "title", `String board.title
  ; "content", `String board.content
  ; "hearth", option_json (fun value -> `String value) board.hearth
  ; "updated_at_unix", option_json (fun value -> `Float value) board.updated_at
  ; "audience", board_audience_to_yojson board.audience
  ]
  @
  match board.kind with
  | Post_created -> []
  | Post_updated { content_updated_at } -> [ "content_updated_at", `Float content_updated_at ]
  | Comment_added { comment_id; parent_id } ->
    [ "comment_id", `String comment_id
    ; "parent_id", option_json (fun value -> `String value) parent_id
    ]
  | Reaction_changed reaction -> board_reaction_change_fields reaction
  | Vote_cast vote -> board_vote_change_fields vote

let assoc_fields ~context = function
  | `Assoc fields -> Ok fields
  | _ -> Error (Printf.sprintf "%s must be a JSON object" context)

let required_field ~context name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s missing required field %s" context name)

let exact_fields ~context ~expected fields =
  let actual = List.map fst fields |> List.sort String.compare in
  let expected = List.sort String.compare expected in
  if actual = expected
  then Ok ()
  else
    Error
      (Printf.sprintf
         "%s fields must be exactly [%s], got [%s]"
         context
         (String.concat "," expected)
         (String.concat "," actual))

let optional_field name fields =
  match List.assoc_opt name fields with
  | Some `Null | None -> None
  | Some value -> Some value

let string_of_json ~context = function
  | `String value -> Ok value
  | _ -> Error (Printf.sprintf "%s must be a string" context)

let bool_of_json ~context = function
  | `Bool value -> Ok value
  | _ -> Error (Printf.sprintf "%s must be a boolean" context)

let float_of_json ~context = function
  | `Float value -> Ok value
  | `Int value -> Ok (float_of_int value)
  | _ -> Error (Printf.sprintf "%s must be a number" context)

let optional_string_field ~context name fields =
  match optional_field name fields with
  | None -> Ok None
  | Some json ->
    let* value = string_of_json ~context:(context ^ "." ^ name) json in
    Ok (Some value)

let optional_float_field ~context name fields =
  match optional_field name fields with
  | None -> Ok None
  | Some json ->
    let* value = float_of_json ~context:(context ^ "." ^ name) json in
    Ok (Some value)

let string_field ~context name fields =
  let* json = required_field ~context name fields in
  string_of_json ~context:(context ^ "." ^ name) json

let bool_field ~context name fields =
  let* json = required_field ~context name fields in
  bool_of_json ~context:(context ^ "." ^ name) json

let float_field ~context name fields =
  let* json = required_field ~context name fields in
  float_of_json ~context:(context ^ "." ^ name) json

let payload_to_yojson = function
  | Board_signal board ->
    `Assoc
      ([ "kind", `String "board_signal" ] @ board_stimulus_fields board)
  | Board_routing_pending board ->
    `Assoc
      ([ "kind", `String "board_routing_pending" ] @ board_stimulus_fields board)
  | Board_attention attention ->
    `Assoc
      ([ "kind", `String "board_attention"
       ; "candidate_id", `String attention.candidate_id
       ; "admission", `String (board_attention_admission_to_string attention.admission)
       ]
       @ board_stimulus_fields attention.signal)
  | Bootstrap -> `Assoc [ "kind", `String "bootstrap" ]
  | Tool_result_ready ready ->
    `Assoc [ "kind", `String "tool_result_ready"; "receipt_id", `String ready.tr_receipt_id
           ; "channel", Keeper_continuation_channel.to_yojson ready.tr_channel ]
  | Fusion_completed fusion ->
    let terminal =
      match fusion.terminal with
      | Fusion_succeeded answer ->
        `Assoc [ "kind", `String "succeeded"; "message", `String answer ]
      | Fusion_failed detail ->
        `Assoc [ "kind", `String "failed"; "message", `String detail ]
      | Fusion_cancelled -> `Assoc [ "kind", `String "cancelled" ]
    in
    `Assoc
      [ "kind", `String "fusion_completed"
      ; "run_id", `String fusion.run_id
      ; "terminal", terminal
      ; "board_post_id", `String fusion.board_post_id
      ; "channel", Keeper_continuation_channel.to_yojson fusion.channel
      ]
  | Schedule_due sw ->
    `Assoc
      [ "kind", `String "schedule_due"
      ; "occurrence_id", `String sw.occurrence_id
      ; "schedule_instance_id", `String sw.schedule_instance_id
      ; "schedule_id", `String sw.schedule_id
      ; "due_at_unix", `Float sw.due_at
      ; "payload_digest", `String sw.payload_digest
      ; "title", option_json (fun value -> `String value) sw.title
      ; "message", `String sw.message
      ; ( "result_delivery"
        , match sw.result_delivery with
          | None -> `Null
          | Some channel -> Keeper_continuation_channel.to_yojson channel )
      ]
  | Ask_answered a ->
    `Assoc
      [ "kind", `String "ask_answered"
      ; "ask_id", `String a.ask_id
      ; "channel", Keeper_continuation_channel.to_yojson a.channel
      ]
  | Connector_attention ca ->
    `Assoc
      [ "kind", `String "connector_attention"
      ; "event_id", `String ca.event_id
      ; "channel", Keeper_continuation_channel.to_yojson ca.channel
      ]
  | Hitl_resolved r ->
    `Assoc
      ([ "kind", `String "hitl_resolved"
       ; "approval_id", `String r.approval_id
       ; "decision", `String (hitl_resolution_decision_to_string r.decision)
       ; "channel", Keeper_continuation_channel.to_yojson r.channel
       ]
       @
       match r.decision with
       | Hitl_approved -> []
       | Hitl_rejected rationale -> [ "rationale", `String rationale ])
  | Completion_authority_rejected rejection ->
    `Assoc
      [ "kind", `String "completion_authority_rejected"
      ; "task_id", `String rejection.car_task_id
      ; "verification_id", `String rejection.car_verification_id
      ; "reason", `String rejection.car_reason
      ; ( "authority_kind"
        , `String
            (Masc_domain.completion_authority_kind rejection.car_authority) )
      ; ( "authority_actor"
        , `String
            (Masc_domain.completion_authority_actor rejection.car_authority) )
      ]
  | Task_cancelled cancellation ->
    `Assoc
      [ "kind", `String "task_cancelled"
      ; "task_id", `String cancellation.tc_task_id
      ; "cancelled_by", `String cancellation.tc_cancelled_by
      ; ( "reason"
        , match cancellation.tc_reason with
          | None -> `Null
          | Some reason -> `String reason )
      ]
  | Workspace_message message ->
    `Assoc
      [ "kind", `String "workspace_message"
      ; "request_id", `String message.wmsg_request_id
      ; "from", `String message.wmsg_from
      ]
  | Delegate_completed dc ->
    let terminal =
      match dc.dc_terminal with
      | Delegate_replied reply ->
        `Assoc [ "kind", `String "replied"; "message", `String reply ]
      | Delegate_no_reply -> `Assoc [ "kind", `String "no_reply" ]
      | Delegate_failed detail ->
        `Assoc [ "kind", `String "failed"; "message", `String detail ]
    in
    `Assoc
      [ "kind", `String "keeper_delegate_completed"
      ; "operation_id", `String dc.dc_operation_id
      ; "keeper", `String dc.dc_keeper
      ; "terminal", terminal
      ]
  | Fork_completed completion ->
    `Assoc [ "kind", `String "fork_completed"
           ; "fork_id", `String completion.fk_id
           ; "receipt", `String completion.fk_receipt
           ; "channel", Keeper_continuation_channel.to_yojson completion.fk_channel ]
  | Owned_job_completed completion ->
    `Assoc [ "kind", `String "owned_job_completed"
           ; "job_id", `String (Keeper_owned_job_identity.Job_id.to_string completion.oj_job_id)
           ; "source", Keeper_owned_job_identity.source_to_json completion.oj_source
           ; "channel", Keeper_continuation_channel.to_yojson completion.oj_channel ]
  | Check_run_finished finish ->
    `Assoc
      [ "kind", `String "check_run_finished"
      ; "run_id", `String finish.cr_run_id
      ; "sentence", `String finish.cr_sentence
      ; "channel", Keeper_continuation_channel.to_yojson finish.cr_channel
      ]
  | Composition_completed cc ->
    let terminal =
      match cc.cc_terminal with
      | Composition_succeeded -> `Assoc [ "kind", `String "succeeded" ]
      | Composition_failed detail ->
        `Assoc [ "kind", `String "failed"; "message", `String detail ]
      | Composition_cancelled reason ->
        `Assoc [ "kind", `String "cancelled"; "message", `String reason ]
    in
    `Assoc
      [ "kind", `String "keeper_composition_completed"
      ; "request_id", `String cc.cc_request_id
      ; "tool", `String cc.cc_tool
      ; "terminal", terminal
      ]
  | Task_outcome outcome ->
    `Assoc
      [ "kind", `String "task_outcome"
      ; "task_id", `String outcome.to_task_id
      ; "verification_id", `String outcome.to_verification_id
      ; "producer", `String outcome.to_producer
      ; ( "authority_kind"
        , `String
            (Masc_domain.completion_authority_kind outcome.to_authority) )
      ; ( "authority_actor"
        , `String
            (Masc_domain.completion_authority_actor outcome.to_authority) )
      ]
  | Patchbay_event event ->
    let base_fields =
      [ "kind", `String "patchbay_event"
      ; "event_id", `String event.pe_event_id
      ; "sentence", `String event.pe_sentence
      ; "outcome", option_json (fun value -> `String value) event.pe_outcome
      ; "operator_authority", `Bool event.pe_operator_authority
      ; ( "cue"
        , option_json
            (fun cue ->
               `Assoc
                 [ "installation_id", `String cue.cue_installation_id
                 ; "output_id", `String cue.cue_output_id
                 ])
            event.pe_cue )
      ]
    in
    let fields =
      match event.pe_operator_summary with
      | None -> base_fields
      | Some summary -> base_fields @ [ "operator_summary", `String summary ]
    in
    `Assoc fields

let continuation_channel_field fields =
  let* json = required_field ~context:"stimulus.payload" "channel" fields in
  Keeper_continuation_channel.of_yojson json

let payload_of_yojson json =
  let context = "stimulus.payload" in
  let* fields = assoc_fields ~context json in
  let kind_count =
    List.fold_left
      (fun count (name, _) -> if String.equal name "kind" then count + 1 else count)
      0
      fields
  in
  let* () =
    if kind_count = 1
    then Ok ()
    else Error (Printf.sprintf "%s.kind must occur exactly once" context)
  in
  let* kind = string_field ~context "kind" fields in
  let parse_board_stimulus () =
    let* board_kind = string_field ~context "board_kind" fields in
    let* kind =
      match board_kind with
      | "post_updated" ->
        let expected =
          ([ "kind"; "board_kind"; "author"; "title"; "content";
             "hearth"; "updated_at_unix"; "audience"; "content_updated_at" ]
           @ if kind = "board_attention" then [ "candidate_id"; "admission" ] else [])
        in
        let* () = exact_fields ~context ~expected fields in
        let* content_updated_at = float_field ~context "content_updated_at" fields in
        if Float.is_finite content_updated_at then Ok (Post_updated {content_updated_at})
        else Error (context ^ ".content_updated_at must be finite")
      | "comment_added" ->
        let expected =
          ([ "kind"; "board_kind"; "author"; "title"; "content";
             "hearth"; "updated_at_unix"; "audience"; "comment_id"; "parent_id" ]
           @ if kind = "board_attention" then [ "candidate_id"; "admission" ] else [])
        in
        let* () = exact_fields ~context ~expected fields in
        let nonempty_id name =
          let* value = string_field ~context name fields in
          if String.trim value = "" then Error (context ^ "." ^ name ^ " must not be empty")
          else Ok value
        in
        let* comment_id = nonempty_id "comment_id" in
        let* parent_json = required_field ~context "parent_id" fields in
        let* parent_id =
          match parent_json with
          | `Null -> Ok None
          | _ -> let* value = nonempty_id "parent_id" in Ok (Some value)
        in
        Ok (Comment_added { comment_id; parent_id })
      | "reaction_changed" ->
        let* target_type_raw = string_field ~context "reaction_target_type" fields in
        let* target_type = board_reaction_target_type_of_string target_type_raw in
        let* target_id = string_field ~context "reaction_target_id" fields in
        let* user_id = string_field ~context "reaction_user_id" fields in
        let* emoji = string_field ~context "reaction_emoji" fields in
        let* reacted = bool_field ~context "reaction_active" fields in
        Ok (Reaction_changed { target_type; target_id; user_id; emoji; reacted })
      | "vote_cast" ->
        let* kind = string_field ~context "vote_target_kind" fields in
        let* target_id = string_field ~context "vote_target_id" fields in
        let* target = board_vote_target_of_strings ~kind ~target_id in
        let* target_author = string_field ~context "vote_target_author" fields in
        let* voter = string_field ~context "vote_voter" fields in
        let* direction_raw = string_field ~context "vote_direction" fields in
        let* direction = board_vote_direction_of_string direction_raw in
        Ok (Vote_cast { target; target_author; voter; direction })
      | _ -> board_stimulus_kind_of_string board_kind
    in
    let* author = string_field ~context "author" fields in
    let* title = string_field ~context "title" fields in
    let* content = string_field ~context "content" fields in
    let* hearth = optional_string_field ~context "hearth" fields in
    let* updated_at = optional_float_field ~context "updated_at_unix" fields in
    let* audience =
      let* json = required_field ~context "audience" fields in
      board_audience_of_yojson ~context json
    in
    Ok { kind; author; title; content; hearth; updated_at; audience }
  in
  match kind with
  | "board_signal" ->
    let* signal = parse_board_stimulus () in
    Ok (Board_signal signal)
  | "board_routing_pending" ->
    let* signal = parse_board_stimulus () in
    let expected = "kind" :: List.map fst (board_stimulus_fields signal) in
    let* () = exact_fields ~context ~expected fields in
    let* () = match signal.updated_at with
      | Some timestamp when not (Float.is_finite timestamp) ->
        Error (context ^ ".updated_at_unix must be finite")
      | None | Some _ -> Ok ()
    in
    Ok (Board_routing_pending signal)
  | "board_attention" ->
    let* candidate_id = string_field ~context "candidate_id" fields in
    if String.equal candidate_id ""
    then Error "stimulus.payload.candidate_id must not be empty"
    else
      let* admission_raw = string_field ~context "admission" fields in
      let* admission = board_attention_admission_of_string admission_raw in
      let* signal = parse_board_stimulus () in
      Ok (Board_attention { candidate_id; signal; admission })
  | "tool_result_ready" ->
    let* () = exact_fields ~context ~expected:[ "kind"; "receipt_id"; "channel" ] fields in
    let* receipt_id = string_field ~context "receipt_id" fields in
    let* channel = required_field ~context "channel" fields in
    let* tr_channel = Keeper_continuation_channel.of_yojson channel in
    if String.length receipt_id = 64 && String.for_all
        (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false) receipt_id
    then Ok (Tool_result_ready { tr_receipt_id = receipt_id; tr_channel })
    else Error "tool result receipt_id must be a lowercase SHA256"
  | "bootstrap" -> Ok Bootstrap
  | "fusion_completed" ->
    let* () =
      exact_fields
        ~context
        ~expected:[ "kind"; "run_id"; "terminal"; "board_post_id"; "channel" ]
        fields
    in
    let* run_id = string_field ~context "run_id" fields in
    let* terminal =
      let* terminal_json = required_field ~context "terminal" fields in
      let* terminal_fields =
        assoc_fields ~context:"stimulus.payload.terminal" terminal_json
      in
      let* terminal_kind =
        string_field ~context:"stimulus.payload.terminal" "kind" terminal_fields
      in
      match terminal_kind with
      | "succeeded" ->
        let* () =
          exact_fields
            ~context:"stimulus.payload.terminal"
            ~expected:[ "kind"; "message" ]
            terminal_fields
        in
        let* answer =
          string_field ~context:"stimulus.payload.terminal" "message" terminal_fields
        in
        Ok (Fusion_succeeded answer)
      | "failed" ->
        let* () =
          exact_fields
            ~context:"stimulus.payload.terminal"
            ~expected:[ "kind"; "message" ]
            terminal_fields
        in
        let* detail =
          string_field ~context:"stimulus.payload.terminal" "message" terminal_fields
        in
        Ok (Fusion_failed detail)
      | "cancelled" ->
        let* () =
          exact_fields
            ~context:"stimulus.payload.terminal"
            ~expected:[ "kind" ]
            terminal_fields
        in
        Ok Fusion_cancelled
      | value -> Error (Printf.sprintf "unknown fusion terminal kind: %s" value)
    in
    let* board_post_id = string_field ~context "board_post_id" fields in
    let* channel = continuation_channel_field fields in
    Ok (Fusion_completed { run_id; terminal; board_post_id; channel })
  | "schedule_due" ->
    let allowed_fields =
      [ "kind"
      ; "occurrence_id"
      ; "schedule_instance_id"
      ; "schedule_id"
      ; "due_at_unix"
      ; "payload_digest"
      ; "title"
      ; "message"
      ; "result_delivery"
      ]
    in
    let field_names = List.map fst fields in
    let* () =
      if
        List.length field_names
        = List.length (List.sort_uniq String.compare field_names)
      then Ok ()
      else Error "stimulus.payload.schedule_due has duplicate fields"
    in
    let* () =
      match
        List.find_opt
          (fun name -> not (List.mem name allowed_fields))
          field_names
      with
      | None -> Ok ()
      | Some name ->
        Error ("stimulus.payload.schedule_due has unknown field: " ^ name)
    in
    let* occurrence_id =
      match List.assoc_opt "occurrence_id" fields with
      | None -> Ok ""
      | Some _ -> string_field ~context "occurrence_id" fields
    in
    let* schedule_instance_id = string_field ~context "schedule_instance_id" fields in
    let* schedule_id = string_field ~context "schedule_id" fields in
    let* due_at = float_field ~context "due_at_unix" fields in
    let* payload_digest = string_field ~context "payload_digest" fields in
    let* title = optional_string_field ~context "title" fields in
    let* message = string_field ~context "message" fields in
    let* result_delivery =
      match List.assoc_opt "result_delivery" fields with
      | None | Some `Null -> Ok None
      | Some channel_json ->
        Keeper_continuation_channel.of_yojson channel_json
        |> Result.map Option.some
    in
    let* () =
      match result_delivery with
      | None -> Ok ()
      | Some _ when String.trim occurrence_id = "" ->
        Error "stimulus.payload.schedule_due delivery requires occurrence_id"
      | Some channel when not (Keeper_continuation_channel.is_routable channel) ->
        Error "stimulus.payload.schedule_due result_delivery must be routable"
      | Some _ -> Ok ()
    in
    Ok
      (Schedule_due
         { occurrence_id
         ; schedule_instance_id
         ; schedule_id
         ; due_at
         ; payload_digest
         ; title
         ; message
         ; result_delivery
         })
  | "connector_attention" ->
    let* event_id = string_field ~context "event_id" fields in
    let* channel = continuation_channel_field fields in
    Ok (Connector_attention { event_id; channel })
  | "ask_answered" ->
    let* ask_id = string_field ~context "ask_id" fields in
    let* channel = continuation_channel_field fields in
    Ok (Ask_answered { ask_id; channel })
  | "hitl_resolved" ->
    let* approval_id = string_field ~context "approval_id" fields in
    let* decision_s = string_field ~context "decision" fields in
    let* decision =
      match decision_s with
      | "approve" -> Ok Hitl_approved
      | "reject" ->
        let* rationale = string_field ~context "rationale" fields in
        Ok (Hitl_rejected rationale)
      | other -> Error (Printf.sprintf "unknown hitl_resolution decision: %s" other)
    in
    let* channel = continuation_channel_field fields in
    Ok (Hitl_resolved { approval_id; decision; channel })
  | "completion_authority_rejected" ->
    let* () =
      exact_fields
        ~context
        ~expected:
          [ "kind"
          ; "task_id"
          ; "verification_id"
          ; "reason"
          ; "authority_kind"
          ; "authority_actor"
          ]
        fields
    in
    let* task_id = string_field ~context "task_id" fields in
    let* verification_id = string_field ~context "verification_id" fields in
    let* reason = string_field ~context "reason" fields in
    let* authority_kind = string_field ~context "authority_kind" fields in
    let* authority_actor = string_field ~context "authority_actor" fields in
    let* () =
      if String.equal (String.trim authority_actor) ""
      then Error "completion authority actor must not be empty"
      else Ok ()
    in
    let* authority =
      match authority_kind with
      | "system_llm_agent" ->
        Ok (Masc_domain.System_llm_agent { agent_run_id = authority_actor })
      | "human_operator" ->
        Ok (Masc_domain.Human_operator { operator_id = authority_actor })
      | value ->
        Error
          (Printf.sprintf
             "unknown completion authority kind: %s"
             value)
    in
    Ok
      (Completion_authority_rejected
         { car_task_id = task_id
         ; car_verification_id = verification_id
         ; car_reason = reason
         ; car_authority = authority
         })
  | "task_cancelled" ->
    let* () =
      exact_fields
        ~context
        ~expected:[ "kind"; "task_id"; "cancelled_by"; "reason" ]
        fields
    in
    let* task_id = string_field ~context "task_id" fields in
    let* cancelled_by = string_field ~context "cancelled_by" fields in
    (* [`Null] is the durable encoding of "no reason given" and round-trips
       back to [None]; a missing field is a malformed record, not a silent
       absence. *)
    let* reason =
      match List.assoc_opt "reason" fields with
      | Some `Null -> Ok None
      | Some (`String reason) -> Ok (Some reason)
      | Some _ -> Error (context ^ ".reason must be a string or null")
      | None -> Error (context ^ ".reason is missing")
    in
    Ok
      (Task_cancelled
         { tc_task_id = task_id; tc_cancelled_by = cancelled_by; tc_reason = reason })
  | "workspace_message" ->
    let* () =
      exact_fields ~context ~expected:[ "kind"; "request_id"; "from" ] fields
    in
    let* request_id = string_field ~context "request_id" fields in
    let* from = string_field ~context "from" fields in
    Ok (Workspace_message { wmsg_request_id = request_id; wmsg_from = from })
  | "keeper_delegate_completed" ->
    let* () =
      exact_fields
        ~context
        ~expected:[ "kind"; "operation_id"; "keeper"; "terminal" ]
        fields
    in
    let* operation_id = string_field ~context "operation_id" fields in
    let* keeper = string_field ~context "keeper" fields in
    let* terminal_json = required_field ~context "terminal" fields in
    let* terminal_fields =
      assoc_fields ~context:"stimulus.payload.terminal" terminal_json
    in
    let* terminal_kind =
      string_field ~context:"stimulus.payload.terminal" "kind" terminal_fields
    in
    let with_message terminal =
      let* () =
        exact_fields
          ~context:"stimulus.payload.terminal"
          ~expected:[ "kind"; "message" ]
          terminal_fields
      in
      let* message =
        string_field ~context:"stimulus.payload.terminal" "message" terminal_fields
      in
      Ok (terminal message)
    in
    let* terminal =
      match terminal_kind with
      | "replied" -> with_message (fun message -> Delegate_replied message)
      | "failed" -> with_message (fun message -> Delegate_failed message)
      | "no_reply" ->
        let* () =
          exact_fields
            ~context:"stimulus.payload.terminal"
            ~expected:[ "kind" ]
            terminal_fields
        in
        Ok Delegate_no_reply
      | value ->
        Error (Printf.sprintf "unknown keeper delegate terminal kind: %s" value)
    in
    Ok
      (Delegate_completed
         { dc_operation_id = operation_id; dc_keeper = keeper; dc_terminal = terminal })
  | "task_outcome" ->
    let* () =
      exact_fields
        ~context
        ~expected:
          [ "kind"
          ; "task_id"
          ; "verification_id"
          ; "producer"
          ; "authority_kind"
          ; "authority_actor"
          ]
        fields
    in
    let* task_id = string_field ~context "task_id" fields in
    let* verification_id = string_field ~context "verification_id" fields in
    let* producer = string_field ~context "producer" fields in
    let* authority_kind = string_field ~context "authority_kind" fields in
    let* authority_actor = string_field ~context "authority_actor" fields in
    let* () =
      if String.equal (String.trim authority_actor) ""
      then Error "completion authority actor must not be empty"
      else Ok ()
    in
    let* authority =
      match authority_kind with
      | "system_llm_agent" ->
        Ok (Masc_domain.System_llm_agent { agent_run_id = authority_actor })
      | "human_operator" ->
        Ok (Masc_domain.Human_operator { operator_id = authority_actor })
      | value ->
        Error
          (Printf.sprintf
             "unknown completion authority kind: %s"
             value)
    in
    Ok
      (Task_outcome
         { to_task_id = task_id
         ; to_verification_id = verification_id
         ; to_producer = producer
         ; to_authority = authority
         })
  | "keeper_composition_completed" ->
    let* () =
      exact_fields
        ~context
        ~expected:[ "kind"; "request_id"; "tool"; "terminal" ]
        fields
    in
    let* request_id = string_field ~context "request_id" fields in
    let* tool = string_field ~context "tool" fields in
    let* terminal_json = required_field ~context "terminal" fields in
    let* terminal_fields =
      assoc_fields ~context:"stimulus.payload.terminal" terminal_json
    in
    let* terminal_kind =
      string_field ~context:"stimulus.payload.terminal" "kind" terminal_fields
    in
    let with_message terminal =
      let* () =
        exact_fields
          ~context:"stimulus.payload.terminal"
          ~expected:[ "kind"; "message" ]
          terminal_fields
      in
      let* message =
        string_field ~context:"stimulus.payload.terminal" "message" terminal_fields
      in
      Ok (terminal message)
    in
    let* terminal =
      match terminal_kind with
      | "succeeded" ->
        let* () =
          exact_fields
            ~context:"stimulus.payload.terminal"
            ~expected:[ "kind" ]
            terminal_fields
        in
        Ok Composition_succeeded
      | "failed" -> with_message (fun message -> Composition_failed message)
      | "cancelled" -> with_message (fun message -> Composition_cancelled message)
      | value ->
        Error (Printf.sprintf "unknown keeper composition terminal kind: %s" value)
    in
    Ok
      (Composition_completed
         { cc_request_id = request_id; cc_tool = tool; cc_terminal = terminal })
  | "fork_completed" ->
    let* () = exact_fields ~context ~expected:["kind";"fork_id";"receipt";"channel"] fields in
    let* fk_id = string_field ~context "fork_id" fields in
    let* fk_receipt = string_field ~context "receipt" fields in
    let* channel = required_field ~context "channel" fields in
    let* fk_channel = Keeper_continuation_channel.of_yojson channel in
    Ok (Fork_completed {fk_id;fk_receipt;fk_channel})
  | "owned_job_completed" ->
    let* () = exact_fields ~context ~expected:["kind";"job_id";"source";"channel"] fields in
    let* id = string_field ~context "job_id" fields in
    let* oj_job_id = Keeper_owned_job_identity.Job_id.of_string id in
    let* source = required_field ~context "source" fields in
    let* oj_source = Keeper_owned_job_identity.source_of_json source in
    let* channel = required_field ~context "channel" fields in
    let* oj_channel = Keeper_continuation_channel.of_yojson channel in
    Ok (Owned_job_completed {oj_job_id;oj_source;oj_channel})
  | "check_run_finished" ->
    let* () =
      exact_fields ~context ~expected:[ "kind"; "run_id"; "sentence"; "channel" ] fields
    in
    let* cr_run_id = string_field ~context "run_id" fields in
    let* cr_sentence = string_field ~context "sentence" fields in
    let* channel = required_field ~context "channel" fields in
    let* cr_channel = Keeper_continuation_channel.of_yojson channel in
    Ok (Check_run_finished { cr_run_id; cr_sentence; cr_channel })
  | "patchbay_event" ->
    let* operator_summary, fields =
      match List.filter (fun (name, _) -> String.equal name "operator_summary") fields with
      | [] -> Ok (None, fields)
      | [ _, `Null ] -> Ok (None, List.remove_assoc "operator_summary" fields)
      | [ _, `String value ] -> Ok (Some value, List.remove_assoc "operator_summary" fields)
      | [ _, _ ] -> Error (Printf.sprintf "%s.operator_summary must be a string or null" context)
      | _ :: _ :: _ -> Error (Printf.sprintf "%s has duplicate field operator_summary" context)
    in
    let* () =
      exact_fields ~context
        ~expected:
          [ "kind"; "event_id"; "sentence"; "outcome"; "operator_authority"; "cue" ]
        fields
    in
    let* event_id = string_field ~context "event_id" fields in
    let* sentence = string_field ~context "sentence" fields in
    let* outcome = optional_string_field ~context "outcome" fields in
    let* operator_authority = bool_field ~context "operator_authority" fields in
    let* cue =
      match optional_field "cue" fields with
      | None -> Ok None
      | Some json ->
        let context = context ^ ".cue" in
        let* cue_fields = assoc_fields ~context json in
        let* () =
          exact_fields ~context ~expected:[ "installation_id"; "output_id" ] cue_fields
        in
        let* cue_installation_id = string_field ~context "installation_id" cue_fields in
        let* cue_output_id = string_field ~context "output_id" cue_fields in
        Ok (Some { cue_installation_id; cue_output_id })
    in
    Ok
      (Patchbay_event
         { pe_event_id = event_id
         ; pe_sentence = sentence
         ; pe_operator_summary = operator_summary
         ; pe_outcome = outcome
         ; pe_operator_authority = operator_authority
         ; pe_cue = cue
         })
  | value -> Error (Printf.sprintf "unknown stimulus payload kind: %s" value)

let stimulus_to_yojson (stimulus : stimulus) =
  `Assoc
    [ "post_id", `String stimulus.post_id
    ; "urgency", `String (urgency_to_string stimulus.urgency)
    ; "arrived_at_unix", `Float stimulus.arrived_at
    ; "payload", payload_to_yojson stimulus.payload
    ]

let stimulus_of_yojson json =
  let context = "stimulus" in
  let* fields = assoc_fields ~context json in
  let* () =
    exact_fields
      ~context
      ~expected:[ "post_id"; "urgency"; "arrived_at_unix"; "payload" ]
      fields
  in
  let* post_id = string_field ~context "post_id" fields in
  let* urgency_s = string_field ~context "urgency" fields in
  let* urgency = urgency_of_string urgency_s in
  let* arrived_at = float_field ~context "arrived_at_unix" fields in
  let* payload_json = required_field ~context "payload" fields in
  let* payload = payload_of_yojson payload_json in
  let stimulus = { post_id; urgency; arrived_at; payload } in
  let* () = validate_fork_completion stimulus in
  Ok stimulus

let schema = "keeper.event_queue.v3"

let encode_queue ~length items =
  `Assoc
    [ "schema", `String schema
    ; "length", `Int length
    ; "items", `List (List.map stimulus_to_yojson items)
    ]

let list_of_json ~context f = function
  | `List items ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        let* parsed = f item in
        loop (parsed :: acc) rest
    in
    loop [] items
  | _ -> Error (Printf.sprintf "%s must be a JSON list" context)

let decode_queue_items json =
  let context = "keeper event queue snapshot" in
  let* fields = assoc_fields ~context json in
  let* schema_value = string_field ~context "schema" fields in
  if not (String.equal schema_value schema)
  then Error (Printf.sprintf "unsupported keeper event queue schema: %s" schema_value)
  else (
    let* items_json = required_field ~context "items" fields in
    list_of_json ~context:"keeper event queue snapshot.items" stimulus_of_yojson items_json)
