let slack_post_team ~slack_reach ~continuation_channel ~channel_id =
  let _, origin =
    External_activity_capture.post_channel `Slack ~channel_id continuation_channel
    |> External_activity.origin
  in
  match origin, slack_reach with
  | Some _ as team, _ -> team
  | None, Channel_gate_slack_state.Through_own_app { team_id } -> Some team_id
  | None, Unreachable _ -> None
;;

let slack_files_held ~base_path ~keeper = function
  | Keeper_surface_post.Slack_text_only -> Ok ()
  | Keeper_surface_post.Slack_files (first, rest) ->
    Keeper_discord_post_files.held ~base_path ~keeper
      (Keeper_surface_post.Files (first, rest))

let slack_files_promoted ~base_path ~keeper = function
  | Keeper_surface_post.Slack_text_only -> Ok ()
  | Keeper_surface_post.Slack_files (first, rest) ->
    Keeper_discord_post_files.promoted ~base_path ~keeper
      (Keeper_surface_post.Files (first, rest))

let mentions_of_post ~mention_user_ids content =
  let ids =
    List.sort_uniq String.compare
      (mention_user_ids @ Keeper_chat_slack_text.called_user_ids content)
  in
  if List.length ids > Keeper_surface_post.max_user_mentions
  then
    Error
      (Printf.sprintf
         "one Slack post mentions at most %d people and groups, counting mention_user_ids \
          and every <@ID> in content"
         Keeper_surface_post.max_user_mentions)
  else Ok ids

(* Approval, replay and the chat receipt must see the same generated blocks
   as chat.postMessage, including any omission notice. *)
let generated_blocks ~mention_user_ids content =
  Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids content
  |> Keeper_chat_slack_blocks.limit_blocks_for_slack

let checked blocks =
  Keeper_surface_post.validate_slack_blocks ~question:false blocks
  |> Result.map (fun () -> blocks)

let rest_on_dashboard =
  `Assoc
    [ "type", `String "section"
    ; ( "text"
      , `Assoc
          [ "type", `String "mrkdwn"
          ; "text", `String "글이 길어 앞부분만 보입니다. 나머지는 대시보드에서 볼 수 있습니다."
          ] )
    ]

(* masc posts a question by itself, as one message. A refusal would leave the
   person in Slack without a word of it, so a text that does not fit shows
   the part that does.

   The secrets of a question were masked before it was recorded. The cleaner of
   a reply would also hide what stands behind a header name. *)
let slack_question_blocks text =
  let mask = Fun.id in
  let drawn text = Keeper_chat_slack_blocks.content_blocks_of_text ~mask ~mentionable:[] text in
  let whole = Keeper_chat_slack_blocks.limit_blocks_for_slack (drawn text) in
  match checked whole with
  | Ok blocks -> blocks
  | Error _ ->
    (match Keeper_chat_slack_pieces.reply_pieces ~mask ~expand_images:true ~reserved:1 text with
     | [] -> whole
     | first :: _ ->
       drawn first @ [ rest_on_dashboard ] |> Keeper_chat_slack_blocks.limit_blocks_for_slack)

(* The blocks a Slack post carries. A message that shares files has no text
   of its own, so beside custom blocks its mentions and content go first as
   blocks; without custom blocks it carries none and they go in its comment.
   chat.postMessage keeps content as the fallback text of custom blocks.
   The list is checked as it will be sent, with every secret masked: a post
   that Slack would refuse, or that would lose its end, never waits for an
   approval. *)
let slack_post_blocks ~mention_user_ids ~content slack_files blocks =
  match slack_files, blocks with
  | Keeper_surface_post.Slack_files _, None -> Ok []
  | Keeper_surface_post.Slack_files _, Some blocks ->
    checked
      (Keeper_chat_slack_blocks.message_blocks_of_text ~mention_user_ids content @ blocks)
    |> Result.map_error (fun detail ->
      detail ^ ". Beside attachment_ids, mentions and content are the first blocks")
  | Keeper_surface_post.Slack_text_only, Some blocks -> checked blocks
  | Keeper_surface_post.Slack_text_only, None ->
    (* A post that goes out ends the turn, so a second part would not follow. *)
    checked (generated_blocks ~mention_user_ids content)
    |> Result.map_error (fun detail ->
      detail
      ^ ". content must fit one Slack message: shorten it, or send the whole text as a file \
         with attachment_ids")

let slack_upload_of_attachment ~approved ~index store sha256 =
  let open Result.Syntax in
  let* file = Keeper_post_uploads.load approved ~index store ~sha256 in
  Ok
    { Slack_rest_client.filename = file.filename
    ; title = Some file.filename
    ; content_type = file.mime_type
    ; bytes = file.bytes
    }

let slack_files_prepare ~base_path ~approved = function
  | Keeper_surface_post.Slack_text_only -> Ok []
  | Keeper_surface_post.Slack_files (first, rest) ->
    let store = Attachment_store.create ~base_path in
    let rec collect index acc = function
      | [] -> Ok (List.rev acc)
      | sha256 :: more ->
        Result.bind (slack_upload_of_attachment ~approved ~index store sha256) (fun spec ->
          collect (index + 1) (spec :: acc) more)
    in
    collect 1 [] (first :: rest)

(* The post and its mention lookup require the same authority.
   Questions always require a verified direct sender. *)
let slack_post_check = function
  | None -> Slack_sender_access.authorize_action
  | Some _ -> Slack_sender_access.authorize_reply
;;

(* A one-shot decision is evidence only inside the callback that spent
   it. Compare the actual post, including its target, thread, files and
   blocks, with the stored request. Never trust the wake's route alone. *)
type slack_post_review =
  | Ordinary_post
  | Reviewed_elsewhere of { reviewer : string; origin : Keeper_continuation_channel.t }
  | Review_without_registration
  | Review_mismatch

let slack_post_review ~base_path ~keeper_name ~continuation_channel ~channel_id ~ask_id
    ~actual_input (authority : Keeper_gate.authorization_source) =
  match authority with
  | One_shot_resolution id ->
    let stored =
      Option.bind (Result.to_option (Keeper_gate_authorization.canonical_base_path base_path))
        (fun base_path ->
          Keeper_approval_queue.consumed_resolution_origin ~base_path ~id ~keeper_name
            ~tool_name:Keeper_gate.connector_post_gate_operation ~input:(actual_input ()))
    in
    (match stored with
     | None -> Review_mismatch
     (* A pending post predating app registration cannot borrow the
        installation that happens to be open when the decision arrives. *)
     | Some (Slack { registration = None; _ }, _) -> Review_without_registration
     | Some ((Slack { channel_id = source; registration = Some _; _ } as origin), reviewer) ->
       if not (Option.fold ~none:false ~some:(Keeper_continuation_channel.same_route origin)
                 continuation_channel)
       then Review_mismatch
       else
         (match reviewer, ask_id with
          | Some reviewer, None when not (String.equal source (String.trim channel_id)) ->
            Reviewed_elsewhere { reviewer; origin }
          | (Some _ | None), (Some _ | None) -> Ordinary_post)
     | Some ((Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _), _) ->
       Ordinary_post)
  | Exact_always_rule _ | Keeper_always_allow | Workspace_always_allow | Readonly_sandbox
  | Local_output | Observed_in_box _ | Judged_by_cable _ -> Ordinary_post
;;

let authorize_slack_post ~keeper ~continuation_channel ~ask_id review token =
  let ordinary () =
    Keeper_surface_channel.authorize_slack_tool ~check:(slack_post_check ask_id) ~keeper ~token ~continuation_channel ()
  in
  match review with
  | Review_without_registration | Review_mismatch -> false
  | Ordinary_post -> ordinary ()
  | Reviewed_elsewhere { reviewer; origin } ->
    ordinary ()
    || Slack_apps.permits_delivery ~keeper_name:keeper ~token (fun ~app_workspace ->
         Slack_sender_access.current_guest_of_reviewer
           (Runtime_account_access.keeper_access_environment ())
           ~keeper ~app_workspace ~reviewer origin)
;;
