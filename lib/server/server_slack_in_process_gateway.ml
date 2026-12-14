(* See .mli for high-level shape.

   The in-process Slack Socket Mode gateway. Mirrors
   {!Server_discord_in_process_gateway}: fork a long-running fiber that runs
   {!Slack_socket_client.run} and, for each triggered event, looks up the
   channel→keeper binding and durably accepts the exact event before the socket
   callback returns. The connector lane then projects only the threaded ACK;
   the durable queue consumer owns the Keeper turn and final reply.

   Ambient parity with the Discord gateway: a human message that
   fails the trigger policy is delivered on the record-only ambient lane —
   persisted as external attention + one chat-store user line, committed as a
   durable [Connector_attention] stimulus, and followed by a best-effort wake
   hint. Reactions are ambient observability signal only: they never start a
   turn on either connector. *)

module State = Channel_gate_slack_state
module Gw = Slack_gateway_state

open Result.Syntax
let ingress_refusal detail = Error (Gw.Retryable_refusal detail)

type original_route = Server_slack_joined_threads.admission_route =
  | Triggered_route
  | Ambient_route

let original_route original =
  Server_slack_joined_threads.admission_route original
  |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)


(* ---------------------------------------------------------------- *)
(* Env-driven config                                                *)
(* ---------------------------------------------------------------- *)

(* Env reads live at the config boundary ({!Env_config_slack}) so this gateway
   holds no direct process-environment lookups:
   - [Env_config_slack.app_token_opt] — [SLACK_APP_TOKEN] ([xapp-...]),
     the Socket Mode credential; absent ⇒ gateway off.
   - [Env_config_slack.bot_token_opt] — [SLACK_BOT_TOKEN] ([xoxb-...]),
     read at start for [auth.test] and again by the shared app's own calls,
     so a rotation does not require a restart. A Keeper's own app takes its
     tokens from its app file once, at start. *)

(* Default trigger policy when none is configured (empty/unset). The
   "quiet, mention-triggered bot" baseline. *)
let default_trigger_policy : Gw.trigger_policy = Gw.Mention_or_thread

(* The TOML walk lives in [Connector_trigger_policy]: this module and the
   Discord sibling each carried a byte-for-byte copy of it. A missing file or
   missing key is "unset" (default applies); an unreadable file, malformed
   TOML, wrong field type, or a value the strict grammar rejects is an explicit
   load error and the gateway does not start — never a silent fallback onto a
   policy the operator did not write (masc#25123 / PR #25126 recut).

   Both types are re-exported by type equation rather than aliased, so this
   module still publishes the constructor names its suite reads. *)

module Policy_load = Connector_trigger_policy.Make (struct
  type policy = Gw.trigger_policy

  let table = Runtime_toml_namespace.(key Slack)
  let parse = Gw.parse_trigger_policy
  let default = default_trigger_policy
end)

type trigger_policy_toml_load = Policy_load.load =
  | Runtime_toml_missing
  | Trigger_policy_missing
  | Trigger_policy_loaded of Gw.trigger_policy

type trigger_policy_load_error = Connector_trigger_policy.load_error =
  | Runtime_toml_unreadable of { path : string; detail : string }
  | Runtime_toml_invalid of { path : string; detail : string }
  | Trigger_policy_invalid of { path : string; detail : string }

let trigger_policy_load_error_to_string = function
  | Runtime_toml_unreadable { path; detail } ->
    Printf.sprintf "cannot read %s: %s" path detail
  | Runtime_toml_invalid { path; detail } ->
    Printf.sprintf "invalid TOML in %s: %s" path detail
  | Trigger_policy_invalid { path; detail } ->
    Printf.sprintf "invalid slack.trigger_policy in %s: %s" path detail
;;

let load_trigger_policy_from_toml ~path = Policy_load.load_from_toml ~path

(* runtime.toml > default — the precedence config/runtime.toml documents for
   this key. A missing file, a missing key and a blank value all mean unset. *)
let resolved_trigger_policy () = Policy_load.resolve ()

let resolved_trigger_policy_for_base_path ~base_path =
  let path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  match load_trigger_policy_from_toml ~path with
  | Error _ as error -> error
  | Ok (Trigger_policy_loaded policy) -> Ok policy
  | Ok (Runtime_toml_missing | Trigger_policy_missing) -> Ok default_trigger_policy
;;

let trigger_policy_sync_mu = Cross_context_mutex.create ()
let last_slack_policy_commit_order : Runtime.config_commit_order option ref = ref None
let last_slack_override_clear_order : Runtime.config_commit_order option ref = ref None

let apply_trigger_policy ?commit_order ?clear_override_for_base_path ?actor policy =
  Cross_context_mutex.with_lock trigger_policy_sync_mu (fun () ->
    let apply_in_order latest apply =
      match commit_order, !latest with
      | Some order, Some prev when Runtime.compare_config_commit_order order prev < 0 -> ()
      | _ ->
        Option.iter (fun order -> latest := Some order) commit_order;
        apply ()
    in
    apply_in_order last_slack_policy_commit_order (fun () ->
      Connector_trigger_params.set_slack_configured policy);
    (* A later enable reads the committed default but never clears an
       override. A pending explicit policy edit must still do that once. *)
    Option.iter
      (fun base_path ->
         apply_in_order last_slack_override_clear_order (fun () ->
           Runtime_params.clear ~base_path ?actor Connector_trigger_params.slack))
      clear_override_for_base_path)
;;

(* What the gateway judges by right now: the operator's override when the
   params surface holds one, otherwise what runtime.toml said at boot. Read
   per step by the client, so a change lands on the next message. *)
let current_trigger_policy () =
  Runtime_params.get Connector_trigger_params.slack
;;
;;

(* ---------------------------------------------------------------- *)
(* Metadata helpers (mirror the Discord gateway)                    *)
(* ---------------------------------------------------------------- *)

let metadata_opt key = function
  | None -> []
  | Some value ->
    let value = String.trim value in
    if String.equal value "" then [] else [ (key, value) ]

let metadata_bool key value = [ (key, string_of_bool value) ]

(* Which binding row admitted the message: a channel row names the channel it
   binds, a direct-messages row the workspace it covers. *)
let binding_metadata = function
  | State.Channel_binding { bound_channel_id } ->
    [ ("slack.binding", "channel"); ("slack.bound_channel_id", bound_channel_id) ]
  | State.Direct_messages_binding { team_id } ->
    [ ("slack.binding", "direct_messages"); ("slack.bound_team_id", team_id) ]
  | State.Keeper_app_binding { team_id } ->
    [ ("slack.binding", "keeper_app"); ("slack.bound_team_id", team_id) ]

(* Slack threads share the parent channel id, so the conversation id is keyed
   on the channel alone (unlike Discord's guild:channel). Consumed by the gate
   recorder to thread the persisted user line. *)
let slack_conversation_id ~channel_id = Printf.sprintf "slack:channel:%s" channel_id

(* The app a gateway serves (RFC a-keeper-has-its-own-slack-app §3.3, §3.4).
   The shared app finds the Keeper by its binding rows and calls Slack with
   the shared bot token. A Keeper's own app always picks that Keeper and
   calls Slack with its own bot token. *)
type gateway_app =
  | Shared_gateway
  | Keeper_gateway of { keeper_name : string; team_id : string; bot_token : string }

let slack_app_of = function
  | Shared_gateway -> Slack_app.Shared
  | Keeper_gateway { keeper_name; _ } -> Slack_app.Keeper_app { keeper_name }

let gateway_bot_token = function
  | Shared_gateway -> Env_config_slack.bot_token_opt ()
  | Keeper_gateway { bot_token; _ } -> Some bot_token

(* A Keeper app's workspace is the one its [auth.test] named at start. *)
let record_event_workspace app team_id =
  match app with
  | Shared_gateway -> Option.iter State.record_workspace_id team_id
  | Keeper_gateway _ -> ()

(* The Keeper an event goes to (RFC a-keeper-has-its-own-slack-app §3.4,
   §3.7). A row an operator wrote by hand may name a Keeper that has its own
   app: the shared app leaves that event, since the Keeper's app receives the
   same message wherever it is a member. *)
type chosen_keeper =
  | Chosen of State.keeper_binding_resolution
  | No_row
  | Row_names_own_app_keeper of State.keeper_binding_resolution

let chosen_of_rows = function
  | Error _ as error -> error
  | Ok None -> Ok No_row
  | Ok (Some (resolution : State.keeper_binding_resolution)) -> (
    match Slack_apps.keeper_route ~keeper_name:resolution.keeper_name with
    | Slack_app.Shared_rows -> Ok (Chosen resolution)
    | Slack_app.Own_app -> Ok (Row_names_own_app_keeper resolution))

let keeper_app_choice ~keeper_name ~team_id ~channel_id =
  Ok
    (Chosen
       { State.keeper_name
       ; incoming_channel_id = channel_id
       ; matched = State.Keeper_app_binding { team_id }
       })

let choose_keeper ~app ~channel_id ~conversation ~team_id =
  match app with
  | Shared_gateway -> chosen_of_rows (State.resolve_keeper_result ~channel_id ~conversation ~team_id)
  | Keeper_gateway { keeper_name; team_id = app_team_id; _ } ->
    keeper_app_choice ~keeper_name ~team_id:app_team_id ~channel_id

(* A session stop and a feedback click find their Keeper the same way. *)
let choose_session_keeper ~app ~channel_id ~team_id =
  match app with
  | Shared_gateway -> chosen_of_rows (State.resolve_session_keeper_result ~channel_id ~team_id)
  | Keeper_gateway { keeper_name; team_id = app_team_id; _ } ->
    keeper_app_choice ~keeper_name ~team_id:app_team_id ~channel_id

(* ACKed and dropped, logged and counted each time, naming the row (§3.4). *)
let drop_row_for_own_app_keeper (resolution : State.keeper_binding_resolution) =
  let row =
    match resolution.matched with
    | State.Channel_binding { bound_channel_id } -> "channel row " ^ bound_channel_id
    | State.Direct_messages_binding { team_id } -> "direct-messages row " ^ team_id
    | State.Keeper_app_binding { team_id } ->
      (* Unreachable: rows never resolve to a Keeper app. *)
      "keeper app " ^ team_id
  in
  Log.Server.warn
    "Slack event dropped: the shared app's %s names keeper=%s, which has its own app"
    row resolution.keeper_name;
  Slack_observability.record_inbound_dispatch Slack_observability.Dropped_keeper_has_own_app;
  Ok (Gw.Intentionally_ignored Gw.Keeper_has_own_app)

(* RFC a-slack-app-is-one-keepers-agent §3.1: a DM the workspace's
   direct-messages row routed carries that workspace in its continuation, so
   [keeper_surface_post] can answer in that DM while the row still names the
   Keeper. A channel row's message carries nothing extra. *)
let slack_continuation ~matched ~conversation ~team_id ~channel_id ~thread_ts ~user_id =
  let channel () = Keeper_continuation_channel.slack ~team_id ~channel_id ~thread_ts ~user_id in
  let direct_message direct_messages_team_id =
    Keeper_continuation_channel.slack_direct_message ~direct_messages_team_id
      ~team_id ~channel_id ~thread_ts ~user_id
  in
  match matched with
  | State.Channel_binding _ -> channel ()
  | State.Direct_messages_binding { team_id = direct_messages_team_id } ->
    direct_message direct_messages_team_id
  | State.Keeper_app_binding { team_id = app_team_id } -> (
    (* RFC a-keeper-has-its-own-slack-app §3.8: every DM of a Keeper's own
       app is that Keeper's. [app_mention] carries no conversation kind; Slack
       sends a DM as [message.im], so [None] is a channel. *)
    match (conversation : Gw.conversation_kind option) with
    | Some Gw.Direct_message -> direct_message app_team_id
    | Some (Gw.Public_channel | Gw.Private_channel | Gw.Group_direct_message | Gw.App_home_messages)
    | None ->
      channel ())

let slack_delivery ~matched ~conversation ~team_id ~channel_id ~channel_name
    ~reply_to_thread_ts ~user_id ~ts ~attachments
  : (Gate_keeper_backend.connector_delivery, string) result
  =
  Result.map
    (fun continuation_channel ->
       { Gate_keeper_backend.continuation_channel
       ; surface =
           Surface_ref.Slack
             { team_id
             ; channel_id
             ; channel_name
             ; thread_ts = Some reply_to_thread_ts
             }
       ; conversation_id = Some (slack_conversation_id ~channel_id)
       ; external_message_id = Some ts
       ; attachments
       ; workspace_id = team_id
       })
    (slack_continuation ~matched ~conversation
       ~team_id ~channel_id ~thread_ts:(Some reply_to_thread_ts) ~user_id)

(* ---------------------------------------------------------------- *)
(* Ambient lane (parity with the Discord gateway)                   *)
(* ---------------------------------------------------------------- *)

(* What a channel is called, for the label a reader sees. [conversations.info]
   answers it once and the name is written down; a workspace without
   [channels:read] never answers, and then the id stands in for the room the
   way it always did.

   Asked at most once per channel per process: the store is the cache. A
   keeper bound to five channels showed the same [discord]/[slack] badge on
   all five before this, so the id was already better than nothing -- a name
   is better still. *)
let resolve_channel_name ~base_dir ~token ~channel_id =
  match
    Keeper_connector_names.recall ~base_dir ~connector:State.channel
      ~scope:Keeper_connector_names.Channel ~id:channel_id
  with
  | Some _ as known -> known
  | None -> (
    match token with
    | None -> None
    | Some token -> (
      match Slack_rest_client.conversations_info ~token ~channel_id () with
      | Error _ ->
        (* A missing scope, a rate limit, a private channel the bot is not in.
           None of those is a reason to stop the message: the id keeps
           standing in, and the next inbound retries. *)
        None
      | Ok { channel_name = None; _ } -> None
      | Ok { channel_name = Some name; _ } ->
        Keeper_connector_names.remember ~base_dir ~connector:State.channel
          ~scope:Keeper_connector_names.Channel ~id:channel_id ~name ();
        Some name))

let slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts =
  Keeper_external_attention.Slack
    { team_id; channel_id; channel_name; thread_ts }

let slack_attention_key ~channel_id ~ts =
  Printf.sprintf "slack:%s:%s" (slack_conversation_id ~channel_id) ts

let record_external_attention ~activity_team_id ~base_dir ~keeper_name ~team_id ~channel_id
    ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content ~mentions_bot
    ~route ~urgency =
  let surface =
    slack_attention_surface ~team_id ~channel_id ~channel_name ~thread_ts
  in
  let conversation_id = slack_conversation_id ~channel_id in
  let dedupe_key = slack_attention_key ~channel_id ~ts in
  let event_id = Keeper_external_attention.event_id_of_dedupe_key dedupe_key in
  let item : Keeper_external_attention.item =
    { event_id
    ; dedupe_key
    ; keeper_name
    ; conversation = { conversation_id; surface }
    ; external_message =
        Some { surface; message_id = ts; reply_to_message_id = thread_ts }
    ; source_label = State.channel
    ; actor =
        { actor_id = Some user_id
        ; display_name = user_name
        ; authority = Keeper_chat_store.External
        ; account = None
        }
    ; urgency
    ; content_preview = content
    ; content_ref = None
    ; received_at =
        Unix.gettimeofday ()
        (* NDT-OK: Slack ingress wall-clock timestamp. The value is persisted
           as event evidence and for pending-order projection; it does not
           branch deterministic policy. *)
    ; metadata =
        [ "route", route
        ; "mentions_bot", string_of_bool mentions_bot
        ; "slack_channel_id", channel_id
        ]
        @ metadata_opt "slack_team_id" team_id
        @ metadata_opt "slack_thread_ts" thread_ts
    }
  in
  (* The event workspace may differ from the gateway's login. Keep the
     activity label separate from the durable attention and replay route. *)
  let* () =
    match Keeper_external_attention.record ?slack_activity_team_id:activity_team_id
            ~base_path:base_dir item with
    | `Recorded | `Duplicate _ -> Ok ()
    | `Error error ->
      Log.Server.warn "slack external attention record failed (channel=%s keeper=%s): %s"
        channel_id keeper_name error;
      Error error
  in
  (* [record]'s bounded tail is an append optimization, not authority for
     original route absence. Resolve the earliest original from the strict
     whole log, including after the tail no longer contains this event. *)
  let* originals = Keeper_external_attention.recorded_items_by_event_ids
    ~base_path:base_dir ~keeper_name ~event_ids:[event_id]
    |> Result.map_error Keeper_external_attention.read_error_to_string in
  match originals with
  | [(id, original)] when String.equal id event_id -> Ok original
  | [] | _ :: _ -> Error "recorded Slack original is absent from its strict complete attention log"


let restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id
    (original : Keeper_external_attention.item) =
  let* source = match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some stored_user, Some message
      when String.equal original.keeper_name keeper_name
        && String.equal original.dedupe_key (slack_attention_key ~channel_id ~ts)
        && String.equal original.event_id (Keeper_external_attention.event_id_of_dedupe_key original.dedupe_key)
        && original.actor.authority = Keeper_chat_store.External
        && String.equal original.source_label State.channel
        && String.equal original.conversation.conversation_id (slack_conversation_id ~channel_id)
        && String.equal stored_user user_id
        && surface.thread_ts = thread_ts
        && String.equal surface.channel_id channel_id
        && String.equal message.message_id ts
        && Surface_ref.equal message.surface original.conversation.surface
        && (match team_id, surface.team_id with
            | Some expected, Some observed -> String.equal expected observed
            | None, None | Some _, None | None, Some _ -> true) ->
      Ok (surface.team_id, surface.channel_id, surface.thread_ts, stored_user, message.message_id)
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _
      | Surface_ref.Webhook _ | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _),
      (Some _ | None), (Some _ | None) ->
      ingress_refusal "original attention does not identify this Slack source and Keeper"
  in
  let* mentioned = match List.filter (fun (key, _) -> String.equal key "mentions_bot") original.metadata with
    | [(_, "true")] -> Ok true | [(_, "false")] -> Ok false
    | [] | _ :: _ -> ingress_refusal "original Slack attention has no unique boolean mention fact" in
  Ok (source, mentioned)

let finish_ambient_original ~base_dir ~keeper_name ~matched ~conversation ~team_id ~channel_id
    ~thread_ts ~ts ~user_id (original : Keeper_external_attention.item) =
  let* (original_team, original_channel, original_thread, original_user, original_message), _ =
    restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original in
  let* request_id = Keeper_chat_delivery_identity.Request_id.of_string original.event_id
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* _ = Keeper_chat_store.append_user_message_once
    ~base_dir ~keeper_name ~content:original.content_preview
    ~delivery_key:(Keeper_chat_delivery_identity.Connector_message request_id)
    ~surface:original.conversation.surface
    ~conversation_id:original.conversation.conversation_id ~external_message_id:original_message
    ~speaker:{Keeper_chat_store.speaker_id=Some original_user;
      speaker_name=original.actor.display_name; speaker_authority=original.actor.authority} ()
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* channel = slack_continuation ~matched ~conversation ~team_id:original_team
    ~channel_id:original_channel ~thread_ts:original_thread ~user_id:original_user
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  let* () = Server_connector_attention_delivery.deliver ~base_path:base_dir
    ~keeper_name ~event_id:original.event_id ~channel
    |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  Slack_observability.record_ambient Slack_observability.Ambient_recorded;
  Ok Gw.Durable_accepted

(* ---------------------------------------------------------------- *)
(* Inbound delivery                                                 *)
(* ---------------------------------------------------------------- *)

type accepted_inbound =
  { channel_id : string
  ; reply_to_thread_ts : string
  ; keeper_name : string
  ; matched : State.binding_match
  ; attention_event_id : (Keeper_external_attention.item, string) result
  ; operation_id : string
  ; outcome : (Channel_gate.outbound_message, Channel_gate.gate_error) result
  }

let default_context_cache = Slack_context_cache.create ()

let effective_team_id ~app ~event_team_id ~gateway_team_id =
  match event_team_id with
  | Some _ as id -> id
  | None ->
    (match gateway_team_id with
     | Some _ as id -> id
     | None ->
       (match app with
        | Shared_gateway -> None
        | Keeper_gateway { team_id; _ } ->
          if String.equal (String.trim team_id) "" then None else Some team_id))

let viewing_context_metadata = function
  | [] -> []
  | entities ->
    let formatted =
      String.concat ", " (List.map Gw.format_app_context_entity entities)
    in
    (* Emit both the Slack-specific diagnostic key and the connector-neutral
       [viewing_context] key projected into [surface_context] by
       {!Gate_keeper_backend.accept_connector}. *)
    [ "slack.viewing_context", formatted
    ; "viewing_context", formatted
    ]

let has_viewable_context entities =
  List.exists
    (function
      | Gw.Channel_context _ | Gw.Message_context _ -> true
      | Gw.Other_context _ -> false)
    entities

let suggested_prompts_for_keeper ~keeper_name ~context_entities
    ~current_task_id ~board_interests =
  let first =
    match current_task_id with
    | Some task_id when not (String.equal (String.trim task_id) "") ->
      { Slack_chat_stream.title = "진행 중인 작업 확인"
      ; message =
          Printf.sprintf "%s, 현재 진행 중인 작업(%s) 상태를 요약해줘."
            keeper_name task_id
      }
    | Some _ | None ->
      { Slack_chat_stream.title = "현재 상태 요약"
      ; message =
          Printf.sprintf "%s, 지금 진행 중인 작업과 최근 맥락을 요약해줘."
            keeper_name
      }
  in
  let context_prompt =
    if has_viewable_context context_entities then
      [ { Slack_chat_stream.title = "보고 있는 채널 요약"
        ; message = "지금 보고 있는 채널의 최근 대화를 핵심만 요약해줘."
        }
      ]
    else []
  in
  let interest_prompts =
    board_interests
    |> List.filter_map (fun raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None
      else
        Some
          { Slack_chat_stream.title = Printf.sprintf "%s 현황" trimmed
          ; message =
              Printf.sprintf "%s, %s 관련 최신 현황과 확인할 점을 정리해줘."
                keeper_name trimmed
          })
  in
  let defaults =
    [ { Slack_chat_stream.title = "오늘 우선순위 정리"
      ; message =
          Printf.sprintf "%s, 오늘 우선 처리할 항목을 정리해줘." keeper_name
      }
    ; { Slack_chat_stream.title = "새 작업 요청하기"
      ; message =
          Printf.sprintf "%s, 새 작업을 맡기고 싶어. 어떤 정보가 필요해?"
            keeper_name
      }
    ]
  in
  let rec take n acc = function
    | [] -> List.rev acc
    | _ when n <= 0 -> List.rev acc
    | x :: rest -> take (n - 1) (x :: acc) rest
  in
  let title = Printf.sprintf "%s에게 무엇을 물어볼까요?" keeper_name in
  let prompts =
    take Slack_chat_stream.max_suggested_prompts []
      ((first :: context_prompt) @ interest_prompts @ defaults)
  in
  (title, prompts)

let read_keeper_prompt_hints ~base_dir ~keeper_name =
  let hints_of_meta (meta : Keeper_meta_contract.keeper_meta) =
    ( Option.map Keeper_id.Task_id.to_string meta.current_task_id
    , meta.board_interests )
  in
  match Keeper_registry.get ~base_path:base_dir keeper_name with
  | Some entry -> hints_of_meta entry.meta
  | None ->
    let path =
      Filename.concat
        (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
        (Keeper_runtime_root_entry.keeper_basename ~keeper_name
           Keeper_runtime_root_entry.Metadata)
    in
    (match
       Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_dir path
     with
     | Ok (Some meta) -> hints_of_meta meta
     | Ok None | Error _ -> (None, []))

let schedule_suggested_prompts ~app ?set_suggested_prompts ~ingress ~clock
    ~base_dir ~channel_id ~team_id ~context_entities () =
  match gateway_bot_token app with
  | None -> ()
  | Some token ->
    (match
       choose_keeper ~app ~channel_id ~conversation:(Some Gw.Direct_message)
         ~team_id
     with
     | Ok (Chosen resolution) ->
       let keeper_name = resolution.State.keeper_name in
       let send =
         match set_suggested_prompts with
         | Some fn -> fn
         | None ->
           fun ~token ~channel_id ~title ~prompts ->
             Slack_chat_stream.set_suggested_prompts ~clock
               ~wait:Slack_chat_stream.Return_at_once ~token ~channel_id ?title
               ~prompts ()
       in
       let lane = Connector_ingress_lane.Keeper_lane keeper_name in
       let event_id =
         Connector_ingress_lane.
           { source = "slack_suggested_prompts"
           ; opaque_id = Printf.sprintf "%s:%s" keeper_name channel_id
           }
       in
       let work () =
         let current_task_id, board_interests =
           read_keeper_prompt_hints ~base_dir ~keeper_name
         in
         let title, prompts =
           suggested_prompts_for_keeper ~keeper_name ~context_entities
             ~current_task_id ~board_interests
         in
         match send ~token ~channel_id ~title:(Some title) ~prompts with
         | Ok () -> ()
         | Error error ->
           Log.Server.debug
             "Slack setSuggestedPrompts best-effort failed keeper=%s channel=%s: %s"
             keeper_name channel_id
             (Format.asprintf "%a" Slack_chat_stream.pp_error error)
       in
       (match Connector_ingress_lane.submit ingress ~lane ~event_id work with
        | Ok () -> ()
        | Error error ->
          Log.Server.debug
            "Slack setSuggestedPrompts handoff skipped keeper=%s channel=%s: %s"
            keeper_name channel_id
            (Connector_ingress_lane.submit_error_to_string error))
     | Ok (No_row | Row_names_own_app_keeper _) | Error _ -> ())

let supported_image_file (file : Gw.inbound_file) =
  match file.Gw.if_mimetype, Gw.inbound_file_download_url file with
  | Some mime, Some url ->
    (match Keeper_vision_tool.validate_media_type mime with
     | Ok _ -> Some (file, url)
     | Error _ -> None)
  | Some _, None | None, (Some _ | None) -> None

let short_rest_error = function
  | Slack_rest_client.Network msg -> "network: " ^ msg
  | Slack_rest_client.Http_status { code; _ } -> Printf.sprintf "http %d" code
  | Slack_rest_client.Slack_api { error } -> "slack api: " ^ error
  | Slack_rest_client.Other msg -> msg

(* Shared cumulative download deadline for all inbound image attachments on
   one Slack Socket Mode event so slow CDN fetches fall back to text metadata
   within Slack's 3-second Socket Mode ACK window. *)
let inbound_image_download_budget_sec = 2.0

(* Download supported inbound Slack image files with the owning app's bot
   token and persist them durably into {!Attachment_store}. Any failure
   (missing [files:read] scope, HTML login redirect, non-Slack host, byte
   budget overflow, cumulative ingress deadline, or store I/O failure) logs a
   warning and degrades cleanly so the text message and its [text_with_files]
   metadata line are never dropped. *)
let download_and_persist_slack_images ~base_dir ~clock ~app ~user_id
    ~(download_file :
       timeout_sec:float ->
       token:string ->
       url:string ->
       max_bytes:int ->
       (Slack_rest_client.downloaded_file, Slack_rest_client.error) result)
    (files : Gw.inbound_file list) =
  let candidates = List.filter_map supported_image_file files in
  match candidates with
  | [] -> []
  | _ :: _ ->
    (match gateway_bot_token app with
     | None ->
       Log.Server.warn
         "slack inbound image download skipped (%d file(s), no bot token); \
          keeping text metadata fallback"
         (List.length candidates);
       []
     | Some token ->
       let store = Attachment_store.create ~base_path:base_dir in
       let max_budget = Keeper_vision_tool.max_image_bytes () in
       let deadline = Eio.Time.now clock +. inbound_image_download_budget_sec in
       let rec collect remaining_budget seen_ids acc = function
         | [] -> List.rev acc
         | (file, url) :: rest ->
           let remaining_sec = deadline -. Eio.Time.now clock in
           if remaining_sec <= 0.0 then (
             Log.Server.warn
               "slack inbound image %s skipped (ingress download deadline \
                exceeded); keeping text metadata fallback"
               file.Gw.if_id;
             List.rev acc)
           else if remaining_budget <= 0 then (
             Log.Server.warn
               "slack inbound image %s skipped (image byte budget exhausted); \
                keeping text metadata fallback"
               file.Gw.if_id;
             collect remaining_budget seen_ids acc rest)
           else
             (match file.Gw.if_size with
              | Some size when size <= 0 ->
                Log.Server.warn
                  "slack inbound image %s has non-positive size (%d); \
                   keeping text metadata fallback"
                  file.Gw.if_id size;
                collect remaining_budget seen_ids acc rest
              | Some size when size > remaining_budget ->
                Log.Server.warn
                  "slack inbound image %s (%d bytes) exceeds remaining image \
                   budget (%d bytes); keeping text metadata fallback"
                  file.Gw.if_id size remaining_budget;
                collect remaining_budget seen_ids acc rest
              | Some _ | None ->
                (match
                   download_file ~timeout_sec:remaining_sec ~token ~url
                     ~max_bytes:remaining_budget
                 with
                 | Error err ->
                   Log.Server.warn
                     "slack inbound image %s download failed (%s); keeping \
                      text metadata fallback"
                     file.Gw.if_id (short_rest_error err);
                   collect remaining_budget seen_ids acc rest
                 | Ok ({ bytes; content_type } : Slack_rest_client.downloaded_file) ->
                   let len = String.length bytes in
                   if len = 0 || len > remaining_budget then (
                     Log.Server.warn
                       "slack inbound image %s size out of bounds (%d bytes); \
                        keeping text metadata fallback"
                       file.Gw.if_id len;
                     collect remaining_budget seen_ids acc rest)
                   else
                     (match Keeper_vision_tool.sniff_image_media_type bytes with
                      | Error reason ->
                        (* Without [files:read], Slack often answers with an
                           HTML login redirect instead of image bytes; magic-
                           byte sniffing catches this and falls back cleanly. *)
                        Log.Server.warn
                          "slack inbound image %s rejected after download \
                           (content_type=%s): %s; keeping text metadata fallback"
                          file.Gw.if_id
                          (Option.value content_type ~default:"unknown")
                          reason;
                        collect remaining_budget seen_ids acc rest
                      | Ok sniffed_mime ->
                        (match
                           Attachment_store.put
                             ~max_bytes:remaining_budget
                             ~declared_mime:sniffed_mime
                             ?filename:file.Gw.if_name
                             ~origin:Attachment_store.Connector_inbound
                             ~created_by:user_id
                             ~retention:Attachment_store.Durable
                             store
                             ~bytes
                         with
                         | Ok (meta : Attachment_store.meta) ->
                           if List.mem meta.id seen_ids then
                             collect remaining_budget seen_ids acc rest
                           else
                             collect
                               (max 0 (remaining_budget - meta.bytes))
                               (meta.id :: seen_ids)
                               (Keeper_chat_operation_payload.Slack_image
                                  { attachment_id = meta.id }
                                :: acc)
                               rest
                         | Error err ->
                           Log.Server.warn
                             "slack inbound image %s persist failed (%s); \
                              keeping text metadata fallback"
                             file.Gw.if_id
                             (Attachment_store.put_error_to_string err);
                           collect remaining_budget seen_ids acc rest))))
       in
       collect max_budget [] [] candidates)

let accept_inbound ~app ~context_cache ~resolved_binding ~dispatch_for_delivery
    ~download_file ~clock ~base_dir ~team_id ~event_team_id ~channel_id
    ~thread_ts ~user_id ~user_name ~text ~files ~ts ~mentions_bot
    ~is_app_mention ~conversation ~context_entities =
  record_event_workspace app team_id;
  match resolved_binding with
  | None ->
    (* No binding for this channel — drop quietly. The bot may sit in channels
       it isn't bound to. *)
    Slack_observability.record_inbound_dispatch
      Slack_observability.Dropped_unbound;
    None
  | Some resolution ->
    let keeper_name = resolution.State.keeper_name in
    (* Reply into the triggering message's thread. [thread_ts]=None is a
       top-level message (a known state, not a parse failure); rooting the reply
       thread at the message's own ts is the intended Slack behavior, so the
       default is total, not permissive. sound-partial: allow *)
    let reply_to_thread_ts = Option.value thread_ts ~default:ts in
    let effective_context_entities =
      match context_entities, is_app_mention, conversation with
      | _ :: _, _, _ -> context_entities
      | [], false, Some (Gw.Direct_message | Gw.App_home_messages) ->
        Slack_context_cache.lookup context_cache ~app:(slack_app_of app)
          ~team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
          ~user_id
      | [], true, _
      | ( []
        , false
        , ( None
          | Some
              ( Gw.Public_channel
              | Gw.Private_channel
              | Gw.Group_direct_message ) ) ) ->
        []
    in
    let metadata =
      [ ("conversation_id", slack_conversation_id ~channel_id)
      ; ("external_message_id", ts)
      ; ("slack.channel_id", channel_id)
      ; ("slack.message_ts", ts)
      ]
      @ binding_metadata resolution.State.matched
      @ metadata_opt "slack.team_id" team_id
      @ metadata_opt "slack.thread_ts" thread_ts
      @ viewing_context_metadata effective_context_entities
      @ metadata_bool "slack.mentions_bot" mentions_bot
      @ metadata_bool "slack.is_app_mention" is_app_mention
      (* Connector-neutral key consumed by the gate recorder: the message named
         this channel's bound keeper, so the persisted user line carries an
         explicit mention even when the text has no literal "@name" token. *)
      @ metadata_bool "mentions_bound_keeper" (mentions_bot || is_app_mention)
    in
    let msg : Channel_gate.inbound_message =
      { channel = State.channel
      ; channel_user_id = user_id
        (* The gate contract requires a non-empty display name; [user_id] is a
           valid fallback when Slack omits [user_name] (a known case, mirroring
           the Discord gateway's id fallback). sound-partial: allow *)
      ; channel_user_name = Option.value user_name ~default:user_id
      ; channel_workspace_id = Option.value team_id ~default:""
        (* sound-partial: allow — [team_id]=None means auth.test could not
           resolve the team (a known state, not a parse failure), so the ""
           default at the stringly gate layer is total, not permissive; the
           typed [delivery.workspace_id] carries the explicit absence
           ([None]). *)
      ; keeper_name
      ; content = text
      ; idempotency_key = Printf.sprintf "slack-msg-%s" ts
        (* Slack sends both [message] and [app_mention] for an @mention; keying
           on the shared [ts] makes the gate's dedup collapse them to one turn. *)
      ; metadata
      }
    in
    (* [user_name] stays an option from here down. Collapsing it to [user_id]
       and wrapping it back into [Some] would read as "Slack told us this
       person is called U09L0RHPW7P": the value reaches [display_name], the
       durable chat row's [speaker_name], and the pane, where an id sits in the
       place a name goes.

       [display_name] is already [string option], so absence has a place to
       live. Only the gate's [channel_user_name] needs a string, and that one
       keeps its documented fallback. *)
    let urgency =
      match mentions_bot || is_app_mention, conversation with
      | true, _ -> Keeper_external_attention.Mention
      | false, Some Gw.Direct_message -> Keeper_external_attention.Direct_message
      | false, (None | Some (Gw.Public_channel | Gw.Private_channel
                            | Gw.Group_direct_message | Gw.App_home_messages)) ->
        Keeper_external_attention.Ambient
    in
    let channel_name = resolve_channel_name ~base_dir ~token:(gateway_bot_token app) ~channel_id in
    let attention_event_id =
      record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id
        ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
        ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text
        ~mentions_bot:(mentions_bot || is_app_mention) ~route:"triggered"
        ~urgency
    in
    let outcome =
      match attention_event_id with
      | Error detail -> Error (Channel_gate.Internal detail)
      | Ok original ->
        (match original_route original with
         | Error (Gw.Retryable_refusal detail) -> Error (Channel_gate.Internal detail)
         | Ok Ambient_route -> Error (Channel_gate.Internal "original Slack event belongs to ambient admission")
         | Ok Triggered_route ->
           match restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original with
           | Error (Gw.Retryable_refusal detail) -> Error (Channel_gate.Internal detail)
           | Ok ((stored_team, stored_channel, _, stored_user, stored_message), stored_mentioned) ->
             let stored_name = original.actor.display_name in
             let stored_channel_name = match original.conversation.surface with
               | Surface_ref.Slack {channel_name;_} -> channel_name
               | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
               | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ -> None in
             let metadata = msg.metadata
               |> List.remove_assoc "slack.team_id"
               |> List.remove_assoc "slack.mentions_bot"
               |> List.remove_assoc "mentions_bound_keeper" in
             let msg = { msg with channel_user_id=stored_user;
               channel_user_name=Option.value stored_name ~default:stored_user;
               channel_workspace_id=Option.value stored_team ~default:"";
               content=original.content_preview;
               metadata=metadata @ metadata_opt "slack.team_id" stored_team
                 @ metadata_bool "slack.mentions_bot" stored_mentioned
                 @ metadata_bool "mentions_bound_keeper" stored_mentioned } in
             let attachments =
               download_and_persist_slack_images ~base_dir ~clock ~app
                 ~user_id:stored_user ~download_file files
             in
             match slack_delivery ~matched:resolution.State.matched ~conversation
               ~team_id:stored_team ~channel_id:stored_channel
               ~channel_name:stored_channel_name ~reply_to_thread_ts
               ~user_id:stored_user ~ts:stored_message ~attachments with
             | Error detail -> Error (Channel_gate.Internal detail)
             | Ok delivery -> Channel_gate.handle_inbound ~dispatch:(dispatch_for_delivery delivery) msg)
    in
    Some
      { channel_id
      ; reply_to_thread_ts
      ; keeper_name
      ; matched = resolution.State.matched
      ; attention_event_id
      ; operation_id = msg.idempotency_key
      ; outcome
      }

(* The gateway's bot token is read at each send, so a send without one fails
   the way a refused request does: logged and counted as a failed reply. *)
let send_reply ~app ~clock ~channel_id ~thread_ts ~text =
  match gateway_bot_token app with
  | None -> Error "SLACK_BOT_TOKEN is unset or empty"
  | Some token ->
    Slack_rest_client.send_message ~clock ~token ~channel_id ~text ~thread_ts ()
    |> Result.map_error (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let deliver_inbound ~app ~clock accepted =
  let { channel_id; reply_to_thread_ts; keeper_name; matched = _
      ; attention_event_id = _; operation_id = _; outcome } = accepted
  in
  match outcome with
     | Error gate_err -> (
       match gate_err with
       | Channel_gate.Dispatch_unavailable ->
         let notice = Printf.sprintf "⚠️ `%s` 오프라인" keeper_name in
         (match
            send_reply ~app ~clock ~channel_id ~thread_ts:reply_to_thread_ts
              ~text:notice
          with
          | Ok _ ->
            Slack_observability.record_inbound_dispatch
              Slack_observability.Dispatch_unavailable;
            Slack_observability.record_reply Slack_observability.Reply_send_ok
          | Error detail ->
            Slack_observability.record_inbound_dispatch
              Slack_observability.Dispatch_unavailable;
            Slack_observability.record_reply
              Slack_observability.Reply_send_failed;
            Log.Server.error
              "slack send unavailable notice failed (channel=%s): %s" channel_id
              detail);
         Log.Server.info
           "slack inbound -> keeper unavailable, notice sent (channel=%s \
            keeper=%s)"
           channel_id keeper_name
       | Channel_gate.Validation _ | Channel_gate.Keeper_error _
       | Channel_gate.Internal _ ->
         Slack_observability.record_inbound_dispatch
           Slack_observability.Gate_error;
         Log.Server.warn
           "slack inbound -> keeper failed (channel=%s keeper=%s): %s" channel_id
           keeper_name
           (Channel_gate.gate_error_to_string gate_err))
     | Ok out ->
       if String.equal out.content "" then begin
                  Slack_observability.record_inbound_dispatch
           Slack_observability.Empty_reply;
         Slack_observability.record_reply Slack_observability.Reply_empty
       end
       else
         match
           send_reply ~app ~clock ~channel_id ~thread_ts:reply_to_thread_ts
             ~text:out.content
         with
         | Ok _ ->
                      Slack_observability.record_inbound_dispatch
             Slack_observability.Reply_sent;
           Slack_observability.record_reply Slack_observability.Reply_send_ok
         | Error detail ->
           Slack_observability.record_inbound_dispatch
             Slack_observability.Reply_send_error;
           Slack_observability.record_reply Slack_observability.Reply_send_failed;
           Log.Server.error "slack send_message failed (channel=%s): %s"
             channel_id detail

let accept_event ~app ~context_cache ~resolved_binding ~dispatch_for_delivery
    ~download_file ~clock ~base_dir ~team_id (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts; user_id; user_name; text; ts; mentions_bot
      ; bot_id; files; conversation; team_id = event_team_id; parent_user_id = _
      ; mentioned_user_ids = _; context_entities } -> (
    (* Files posted with no message arrive with [text] empty; the files are
       then the whole message. Both lanes compose the same body. *)
    let text = Gw.text_with_files ~text ~files in
    match bot_id with
    | Some _ ->
      (* Bot/app author — skip to avoid connector loops (a bot replying to a
         bot, including itself under the [All] policy). The loop guard lives
         here, where the outbound side is known, not in the pure FSM. *)
      Slack_observability.record_gateway_event ~route:Slack_observability.Control
        Slack_observability.Ignored;
      None
    | None ->
      Slack_observability.record_gateway_event
        ~route:Slack_observability.Triggered Slack_observability.Message_create;
      accept_inbound ~app ~context_cache ~resolved_binding ~dispatch_for_delivery
        ~download_file ~clock ~base_dir ~team_id ~event_team_id ~channel_id
        ~thread_ts ~user_id ~user_name ~text ~files ~ts ~mentions_bot
        ~is_app_mention:false ~conversation ~context_entities)
  | Gw.App_mention { channel_id; thread_ts; user_id; text; ts; files } ->
    let text = Gw.text_with_files ~text ~files in
    Slack_observability.record_gateway_event ~route:Slack_observability.Triggered
      Slack_observability.App_mention;
    accept_inbound ~app ~context_cache ~resolved_binding ~dispatch_for_delivery
      ~download_file ~clock ~base_dir ~team_id ~event_team_id:None ~channel_id
      ~thread_ts ~user_id ~user_name:None ~text ~files ~ts ~mentions_bot:true
      ~is_app_mention:true
      ~conversation:None ~context_entities:[]
  | Gw.Reaction_added _ ->
    (* Unreachable from the FSM's triggered lane: reactions are emitted on the
       ambient lane only (see {!Slack_gateway_state.step}). Kept explicit for
       the closed sum; the ambient handler records the same observability. *)
    Slack_observability.record_gateway_event ~route:Slack_observability.Ambient
      Slack_observability.Reaction_added;
    None
  | Gw.Agent_session_stopped _ | Gw.Feedback_given _ | Gw.Tool_approval_action _
  | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ ->
    (* [submit_event] handles control/observational events directly; none start a turn. *)
    None
  | Gw.Ignored_event _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Ignored;
    None

(* Inbound identity rendering (issue #28376): resolve the author's display
   label before the event reaches the triggered/ambient lanes, so keeper
   prompts and durable transcripts carry a name instead of a raw id.
   Rendering only — [user_id] stays the identity key everywhere (dedup,
   speaker_id, continuation channels). Mentions in the text are rendered
   later, by [rewrite_mentions], once the channel's Keeper is known. Without
   a directory (no bot token) events pass through unchanged. *)
let resolve_event_identity ?user_directory (ev : Gw.slack_event) =
  match user_directory with
  | None -> ev
  | Some directory ->
    (match ev with
     | Gw.Message_create ({ user_id; user_name; _ } as message) ->
       let user_name =
         match user_name with
         | Some _ as supplied -> supplied
         | None -> Slack_user_directory.display_label directory ~user_id
       in
       Gw.Message_create { message with user_name }
     | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
     | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
     | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
     | Gw.Ignored_event _ -> ev)

(* Mention rendering (issues #28376, #28401): [<@U…>] escapes become [@label]
   before the text reaches keeper prompts and durable transcripts. It waits
   for the channel binding because one mention cannot be named without it:
   the bot's own. One Slack app serves every bound channel, so the bot's
   mention means the Keeper this channel is bound to and is written as that
   Keeper's name. Runs after [decode_event], so [mentions_bot] was already
   detected on the raw wire text. Without a directory (no bot token) the wire
   text passes through. *)
let rewrite_mentions ?user_directory ?bot_user_id ~keeper_name text =
  match user_directory with
  | None -> text
  | Some directory ->
    let self : Slack_user_directory.self =
      match bot_user_id with
      | None -> Slack_user_directory.Bot_user_id_unknown
      | Some bot_user_id ->
        Slack_user_directory.Bound_keeper { bot_user_id; keeper_name }
    in
    Slack_user_directory.rewrite_mentions directory ~self
      ~known_keeper_of_bot:(fun user_id ->
        Slack_apps.keeper_name_of_bot_user_id ~user_id)
      text

let rewrite_event_mentions ?user_directory ?bot_user_id ~keeper_name
    (ev : Gw.slack_event) =
  let rewrite = rewrite_mentions ?user_directory ?bot_user_id ~keeper_name in
  match ev with
  | Gw.Message_create ({ text; _ } as message) ->
    Gw.Message_create { message with text = rewrite text }
  | Gw.App_mention ({ text; _ } as mention) ->
    Gw.App_mention { mention with text = rewrite text }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ev

(* What the directory found, written down, and what it did not find, read back.

   [Slack_user_directory] caches in memory: an hour for a name, five minutes
   for a failure, and nothing at all across a restart. So the same person
   arrives named on one message and id-shaped on the next -- one channel had
   twelve of each from one human.

   A live answer always wins and is remembered. Recall speaks only where there
   is no live answer and there was one before: a name we have seen, not a name
   we are asserting. Kept out of [resolve_event_identity] because that one is
   rendering-only by contract and this reaches the disk. *)
let remember_resolved_names ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create ({ user_id; user_name; _ } as message) -> (
    match user_name with
    | Some name ->
      Keeper_connector_names.remember ~base_dir ~connector:State.channel
        ~scope:Keeper_connector_names.Person ~id:user_id ~name ();
      ev
    | None ->
      (match
         Keeper_connector_names.recall ~base_dir ~connector:State.channel
           ~scope:Keeper_connector_names.Person ~id:user_id
       with
       | None -> ev
       | Some name -> Gw.Message_create { message with user_name = Some name }))
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ -> ev

let accepted_receipt (accepted : accepted_inbound) =
  let* _ = accepted.attention_event_id |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
  match accepted.outcome with
  | Error error ->
    (match error with
     | Channel_gate.Validation Gate_protocol.Empty_content ->
       Ok (Gw.Intentionally_ignored Gw.Empty_message)
     | Channel_gate.Validation (Gate_protocol.Content_too_long _) ->
       Ok (Gw.Intentionally_ignored Gw.Oversized_message)
     | Channel_gate.Validation (Gate_protocol.Empty_keeper_name
         | Gate_protocol.Empty_channel_user_id | Gate_protocol.Empty_idempotency_key)
     | Channel_gate.Keeper_error _ | Channel_gate.Dispatch_unavailable | Channel_gate.Internal _ ->
       ingress_refusal (Channel_gate.gate_error_to_string error))
  | Ok { message_request = None; _ } ->
    ingress_refusal "connector dispatch returned no durable operation receipt"
  | Ok { message_request = Some request; _ } ->
    if not (String.equal request.request_id accepted.operation_id
      && String.equal request.destination_type "keeper"
      && String.equal request.destination_id accepted.keeper_name
      && String.equal request.channel State.channel) then
      ingress_refusal "connector operation receipt does not identify its original event and Keeper"
    else
      match request.status with
      | Gate_protocol.Accepted | Gate_protocol.Queued | Gate_protocol.Running
      | Gate_protocol.Done | Gate_protocol.Failed | Gate_protocol.Cancelled -> Ok Gw.Durable_accepted
      | Gate_protocol.Acceptance_uncertain | Gate_protocol.Lost ->
        ingress_refusal "connector operation acceptance is unconfirmed"

(* A person pressed the stop button of an agent session (RFC
   a-slack-app-is-one-keepers-agent §3.3). The session's Keeper is found as a
   message's would be, by the channel's row, else by the direct-messages row
   of the workspace the wrapper names. The stop itself reaches only that
   Keeper's work whose source answers this thread. A store that cannot answer
   withholds the ACK so Slack sends the stop again. *)
let stop_agent_session ~app ~base_dir ~channel_id ~thread_ts ~pressed_at ~event_team_id =
  match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
  | Error reason ->
    let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
    Log.Server.error "Slack session stop binding unavailable channel=%s thread=%s: %s"
      channel_id thread_ts detail;
    ingress_refusal detail
  | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution) ->
    (match
       Server_slack_session_stop.stop ~base_path:base_dir
         ~keeper_name:resolution.State.keeper_name ~channel_id ~thread_ts ~pressed_at
     with
     | Error detail ->
       Log.Server.error "Slack session stop failed keeper=%s channel=%s thread=%s: %s"
         resolution.State.keeper_name channel_id thread_ts detail;
       ingress_refusal detail
     | Ok { Server_slack_session_stop.interrupted; cancelled } ->
       Log.Server.info
         "Slack session stopped keeper=%s channel=%s thread=%s interrupted=%b cancelled=%d"
         resolution.State.keeper_name channel_id thread_ts interrupted cancelled;
       Ok Gw.Durable_accepted)

(* A triggered row in a thread makes the Keeper a member of it (RFC
   a-keeper-has-its-own-slack-app §3.5): later replies there are turns too. *)
let remember_joined_thread ~base_dir ~keeper_name (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create { channel_id; thread_ts; ts; _ } | Gw.App_mention { channel_id; thread_ts; ts; _ } ->
    Server_slack_joined_threads.remember_turn ~base_dir ~keeper_name
      { channel_id; root_ts = Option.value thread_ts ~default:ts }
  | Gw.Reaction_added _ | Gw.Agent_session_stopped _ | Gw.Feedback_given _
  | Gw.Tool_approval_action _ | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ()

let default_edit_message ~app ~clock ~channel_id ~ts ~text ~blocks =
  match gateway_bot_token app with
  | None -> Error "SLACK_BOT_TOKEN is unset or empty"
  | Some token ->
    Slack_rest_client.edit_message ~clock ~token ~channel_id ~ts ~text ~blocks ()
    |> Result.map_error
         (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let default_post_ephemeral ~app ~clock ~channel_id ~user_id ?thread_ts ~text () =
  match gateway_bot_token app with
  | None -> Error "SLACK_BOT_TOKEN is unset or empty"
  | Some token ->
    Slack_rest_client.post_ephemeral ~clock ~token ~channel_id ~user_id
      ?thread_ts ~text ()
    |> Result.map_error
         (Format.asprintf "slack rest error: %a" Slack_rest_client.pp_error)

let tool_approval_decision_of_slack = function
  | Slack_tool_approval.Approve -> Keeper_tool_approval_registry.Approve
  | Slack_tool_approval.Deny -> Keeper_tool_approval_registry.Deny

let tool_approval_outcome_label = function
  | Slack_tool_approval.Approve -> "승인됨"
  | Slack_tool_approval.Deny -> "거절됨"

let tool_approval_late_outcome_label = function
  | Slack_tool_approval.Approve -> "만료 후 승인 기록됨 (재시도 시 1회 적용)"
  | Slack_tool_approval.Deny -> "만료 후 거절 기록됨 (재시도 시 1회 적용)"

(* Handle an interactive Approve/Deny tool-approval button click from Slack.
   Security & authority contract:
   1. The click must arrive on the Slack app that owns [keeper_name] (dedicated
      [Keeper_gateway] for that keeper, or [Shared_gateway] bound to that
      keeper's channel/DM while the keeper has [Shared_rows]).
   2. The clicked [(keeper_name, approval_id, channel_id, message_ts)] must
      match an active or recently timed-out prompt MASC actually posted into
      Slack (blocks forged button payloads and arbitrary message overwrites).
   3. Clicking [user_id] must pass {!Slack_tool_approval.authorize_actor}:
      an Operator Keeper ([operator_keeper_authorized = true], blocking
      Person Keepers), AND a [presser] whose Slack link names a masc person
      who may change the Keeper, or, where links are not in force, an
      explicitly configured [User_only] Slack operator. Other Slack users
      can never self-approve held tool calls; they receive an ephemeral
      refusal while any shared prompt remains untouched. *)
let handle_tool_approval_action ~app ~ingress ~clock ~base_dir
    ~approval_registry ~approval_late_store ~trigger_policy ~presser
    ~operator_keeper_authorized ~edit_message ~post_ephemeral ~channel_id
    ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision
    ~event_team_id =
  Slack_observability.record_gateway_event ~route:Slack_observability.Control
    Slack_observability.Tool_approval_answered;
  let schedule_slack_ui ~opaque_id run =
    let lane = Connector_ingress_lane.Keeper_lane keeper_name in
    let event_id =
      Connector_ingress_lane.{ source = "slack_tool_approval"; opaque_id }
    in
    match Connector_ingress_lane.submit ingress ~lane ~event_id run with
    | Ok () -> ()
    | Error error ->
      Log.Server.warn
        "Slack tool approval UI update handoff failed keeper=%s approval_id=%s: %s"
        keeper_name approval_id
        (Connector_ingress_lane.submit_error_to_string error)
  in
  let send_ephemeral ~reply_thread_ts ~text =
    schedule_slack_ui ~opaque_id:(approval_id ^ ":ephemeral") (fun () ->
      match
        post_ephemeral ~channel_id ~user_id ?thread_ts:reply_thread_ts ~text ()
      with
      | Ok () -> ()
      | Error detail ->
        Log.Server.warn
          "Slack tool approval ephemeral notice failed keeper=%s approval_id=%s channel=%s: %s"
          keeper_name approval_id channel_id detail)
  in
  let only_user_id =
    match trigger_policy with
    | Gw.User_only id -> Some id
    | Gw.Mention_only | Gw.Mention_or_thread | Gw.All -> None
  in
  let unauthorized_notice =
    match presser with
    | Slack_tool_approval.Links_not_in_force ->
      "이 도구 승인 요청은 설정된 운영자만 Slack에서 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
    | Slack_tool_approval.Linked_and_allowed | Slack_tool_approval.Not_allowed _ ->
      "이 도구 승인 요청은 이 Keeper를 다룰 수 있는 masc 계정에 연결된 Slack 계정만 응답할 수 있습니다. 대시보드 또는 TUI에서 승인해 주세요."
  in
  let expired_notice = "이미 처리되었거나 만료된 도구 승인 요청입니다." in
  let now = Eio.Time.now clock in
  match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
  | Error reason ->
    let detail =
      Channel_gate_binding_store.binding_store_error_to_string reason
    in
    Log.Server.error
      "Slack tool approval binding unavailable channel=%s approval_id=%s: %s"
      channel_id approval_id detail;
    ingress_refusal detail
  | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) ->
    drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution)
    when not (String.equal resolution.State.keeper_name keeper_name) ->
    Log.Server.warn
      "Slack tool approval rejected: payload names keeper=%s but channel=%s belongs to %s"
      keeper_name channel_id resolution.State.keeper_name;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Ok (Chosen _) ->
    (match Slack_tool_approval.find_prompt ~now ~approval_id with
     | None ->
       Log.Server.info
         "Slack tool approval ignored: no active prompt keeper=%s approval_id=%s channel=%s"
         keeper_name approval_id channel_id;
       let notice =
         match
           Slack_tool_approval.authorize_actor ~presser ~only_user_id
             ~operator_keeper_authorized ~clicking_user_id:user_id
         with
         | Slack_tool_approval.Unauthorized _ -> unauthorized_notice
         | Slack_tool_approval.Authorized -> expired_notice
       in
       send_ephemeral ~reply_thread_ts:thread_ts ~text:notice;
       Ok (Gw.Intentionally_ignored Gw.Observational_event)
     | Some prompt ->
       let message_ts_matches =
         match prompt.message_ts with
         | Some expected_ts -> String.equal expected_ts message_ts
         | None -> false
       in
       let thread_ts_matches =
         match prompt.thread_ts, thread_ts with
         | Some expected, Some actual -> String.equal expected actual
         | Some _, None | None, (Some _ | None) -> true
       in
       if
         not
           (String.equal prompt.keeper_name keeper_name
            && String.equal prompt.channel_id channel_id
            && message_ts_matches
            && thread_ts_matches)
       then (
         Log.Server.warn
           "Slack tool approval rejected: click coordinates mismatch registered prompt keeper=%s approval_id=%s channel=%s message_ts=%s"
           keeper_name approval_id channel_id message_ts;
         Ok (Gw.Intentionally_ignored Gw.Observational_event))
       else
         let reply_thread_ts =
           match thread_ts with
           | Some _ as ts -> ts
           | None -> prompt.thread_ts
         in
         match
           Slack_tool_approval.authorize_actor ~presser ~only_user_id
             ~operator_keeper_authorized ~clicking_user_id:user_id
         with
         | Slack_tool_approval.Unauthorized reason ->
           Log.Server.warn
             "Slack tool approval unauthorized keeper=%s approval_id=%s user=%s channel=%s: %s"
             keeper_name approval_id user_id channel_id reason;
           send_ephemeral ~reply_thread_ts ~text:unauthorized_notice;
           Ok (Gw.Intentionally_ignored Gw.Observational_event)
         | Slack_tool_approval.Authorized ->
           let registry_decision = tool_approval_decision_of_slack decision in
           let schedule_update ~opaque_suffix ~outcome_label ~actor =
             let blocks =
               Slack_tool_approval.settled_blocks
                 ~tool_call_name:prompt.tool_call_name ~outcome_label ~actor
             in
             let text =
               Slack_tool_approval.settled_fallback_text
                 ~tool_call_name:prompt.tool_call_name ~outcome_label ~actor
             in
             schedule_slack_ui ~opaque_id:(approval_id ^ opaque_suffix) (fun () ->
               match edit_message ~channel_id ~ts:message_ts ~text ~blocks with
               | Ok () -> ()
               | Error detail ->
                 Log.Server.warn
                   "Slack tool approval chat.update failed keeper=%s approval_id=%s channel=%s: %s"
                   keeper_name approval_id channel_id detail)
           in
           let try_remember_late () =
             match
               Keeper_late_approval.remember_late
                 approval_late_store
                 ~now
                 ~base_path:base_dir
                 ~keeper_name
                 ~tool_call_id:prompt.tool_call_id
                 ~approval_id
                 ~actor:("slack:" ^ user_id)
                 registry_decision
                 ()
             with
             | Keeper_late_approval.Remembered _ -> true
             | Keeper_late_approval.No_matching_ask -> false
           in
           (match prompt.settlement with
            | Slack_tool_approval.Settled_via_slack _ ->
              Log.Server.info
                "Slack tool approval already settled via Slack keeper=%s approval_id=%s user=%s"
                keeper_name approval_id user_id;
              send_ephemeral ~reply_thread_ts ~text:expired_notice;
              Ok (Gw.Intentionally_ignored Gw.Observational_event)
            | Slack_tool_approval.Timed_out_pending_late _ ->
              if
                Slack_tool_approval.claim_late_settlement ~now ~approval_id
                && try_remember_late ()
              then (
                let outcome_label = tool_approval_late_outcome_label decision in
                Log.Server.info
                  "Slack late tool approval remembered keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                  keeper_name prompt.tool_call_name approval_id
                  (Slack_tool_approval.decision_to_string decision)
                  user_id;
                schedule_update ~opaque_suffix:":late_update" ~outcome_label
                  ~actor:(Some user_id);
                Ok Gw.Durable_accepted)
              else (
                Log.Server.info
                  "Slack late tool approval expired or already consumed keeper=%s approval_id=%s user=%s"
                  keeper_name approval_id user_id;
                send_ephemeral ~reply_thread_ts ~text:expired_notice;
                Ok (Gw.Intentionally_ignored Gw.Observational_event))
            | Slack_tool_approval.Open ->
              let outcome_label = tool_approval_outcome_label decision in
              (* Claim exclusive [chat.update] ownership BEFORE calling
                 [Keeper_tool_approval_registry.settle] so {!Keeper_chat_slack}
                 never races to issue a duplicate update or erase [<@USER>]. *)
              if
                not
                  (Slack_tool_approval.claim_slack_settlement ~approval_id
                     ~actor:user_id ~outcome_label)
              then (
                send_ephemeral ~reply_thread_ts ~text:expired_notice;
                Ok (Gw.Intentionally_ignored Gw.Observational_event))
              else
                let settled =
                  Keeper_tool_approval_registry.settle
                    ~base_path:base_dir
                    approval_registry
                    ~keeper_name
                    ~tool_call_id:prompt.tool_call_id
                    ~approval_id
                    registry_decision
                in
                if settled then (
                  Log.Server.info
                    "Slack tool approval settled keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                    keeper_name prompt.tool_call_name approval_id
                    (Slack_tool_approval.decision_to_string decision)
                    user_id;
                  schedule_update ~opaque_suffix:":update" ~outcome_label
                    ~actor:(Some user_id);
                  Ok Gw.Durable_accepted)
                else if try_remember_late () then (
                  let late_label = tool_approval_late_outcome_label decision in
                  Slack_tool_approval.update_slack_settlement ~approval_id
                    ~actor:user_id ~outcome_label:late_label;
                  Log.Server.info
                    "Slack late tool approval remembered keeper=%s tool=%s approval_id=%s decision=%s actor=%s"
                    keeper_name prompt.tool_call_name approval_id
                    (Slack_tool_approval.decision_to_string decision)
                    user_id;
                  schedule_update ~opaque_suffix:":late_update"
                    ~outcome_label:late_label ~actor:(Some user_id);
                  Ok Gw.Durable_accepted)
                else (
                  Slack_tool_approval.remove_prompt ~approval_id;
                  Log.Server.info
                    "Slack tool approval already settled or expired keeper=%s approval_id=%s user=%s"
                    keeper_name approval_id user_id;
                  schedule_update ~opaque_suffix:":stale_update"
                    ~outcome_label:"이미 처리됨 / 만료됨" ~actor:None;
                  send_ephemeral ~reply_thread_ts ~text:expired_notice;
                  Ok (Gw.Intentionally_ignored Gw.Observational_event))))

(* The page where a person links their Slack account, opened on their own
   workspace ([Slack_link_routes.page], user decision 2026-12-14). [None]
   when no base URL of the workspace is configured. *)
let slack_link_page_url ~sender_team_id =
  match Env_config_core.masc_http_base_url_opt () with
  | None -> None
  | Some base ->
    let query =
      match Option.map Authz_types.Slack_team_id.of_string sender_team_id with
      | Some (Ok team) -> "?team=" ^ Authz_types.Slack_team_id.to_string team
      | Some (Error (_ : Authz_id.error)) | None -> ""
    in
    Some (base ^ Slack_link_routes.page_path ^ query)

let sender_not_linked_notice ~sender_team_id =
  match slack_link_page_url ~sender_team_id with
  | Some url ->
    "이 Slack 계정은 masc 계정에 연결되어 있지 않습니다. 여기에서 연결한 뒤 다시 말을 걸어 주세요: "
    ^ url
  | None ->
    "이 Slack 계정은 masc 계정에 연결되어 있지 않습니다. 연결 페이지 주소는 운영자에게 물어 주세요."

let sender_not_allowed_notice =
  "이 Slack 계정에 연결된 masc 계정은 이 Keeper와 대화할 수 없습니다."

type sender_gate =
  | Sender_admitted
  | Sender_turned_away of (Gw.ingress_receipt, Gw.ingress_refusal) result

(* Who a Keeper answers through a Slack app (user decision 2026-12-14): a
   Slack account linked to a masc person who may send the Keeper a turn
   ([Slack_sender_access]). It runs once the Keeper is known and before
   anything of the message is kept: no download, no attention row, no turn.
   A refused writer is told why in an ephemeral only they see, and the
   envelope is ACKed. A zone that cannot be trusted refuses the envelope, so
   Slack sends it again. Log lines carry ids and codes, not the text. *)
let gate_sender ~ingress ~post_ephemeral ~keeper_name ~channel_id ~thread_ts ~event_id
    ~user_id ~sender_team_id =
  let decision =
    Slack_sender_access.decide (Runtime_account_access.keeper_access_environment ())
      ~keeper:keeper_name ~sender_team_id ~sender_user_id:user_id
  in
  let log_refusal () =
    Log.Server.info
      "Slack sender turned away keeper=%s channel=%s user=%s team=%s event=%s decision=%s"
      keeper_name channel_id user_id
      (Option.value sender_team_id ~default:"(none)")
      event_id (Slack_sender_access.decision_code decision)
  in
  let tell text =
    let run () =
      match post_ephemeral ~channel_id ~user_id ?thread_ts ~text () with
      | Ok () -> ()
      | Error detail ->
        Log.Server.warn "Slack sender notice failed keeper=%s channel=%s event=%s: %s"
          keeper_name channel_id event_id detail
    in
    match
      Connector_ingress_lane.submit ingress
        ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
        ~event_id:{ Connector_ingress_lane.source = "slack_sender_gate"; opaque_id = event_id }
        run
    with
    | Ok () -> ()
    | Error error ->
      Log.Server.warn "Slack sender notice handoff failed keeper=%s event=%s: %s"
        keeper_name event_id (Connector_ingress_lane.submit_error_to_string error)
  in
  match decision with
  | Slack_sender_access.Linked_and_allowed (_ : Authz_types.User_id.t)
  | Slack_sender_access.Links_not_in_force -> Sender_admitted
  | Slack_sender_access.Not_linked ->
    log_refusal ();
    tell (sender_not_linked_notice ~sender_team_id);
    Sender_turned_away (Ok (Gw.Intentionally_ignored Gw.Sender_not_linked))
  | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal) ->
    log_refusal ();
    tell sender_not_allowed_notice;
    Sender_turned_away (Ok (Gw.Intentionally_ignored Gw.Sender_not_allowed))
  | Slack_sender_access.Zone_uncertain uncertain ->
    Log.Server.error
      "Slack sender not judged, the authorization zone is uncertain keeper=%s channel=%s event=%s: %s"
      keeper_name channel_id event_id (Authz_zone.uncertain_detail uncertain);
    Sender_turned_away (ingress_refusal (Authz_zone.uncertain_to_string uncertain))
  | Slack_sender_access.No_access_environment ->
    Log.Server.error
      "Slack sender not judged, the process published no access keeper=%s channel=%s event=%s"
      keeper_name channel_id event_id;
    Sender_turned_away (Ok (Gw.Intentionally_ignored Gw.Sender_unjudged))

(* The presser of a tool approval button, judged like the writer of a
   message ([gate_sender]) on the Keeper the button names. *)
let tool_approval_presser ~keeper_name ~user_team_id ~user_id =
  match
    Slack_sender_access.decide (Runtime_account_access.keeper_access_environment ())
      ~keeper:keeper_name ~sender_team_id:user_team_id ~sender_user_id:user_id
  with
  | Slack_sender_access.Links_not_in_force -> Slack_tool_approval.Links_not_in_force
  | Slack_sender_access.Linked_and_allowed (_ : Authz_types.User_id.t) ->
    Slack_tool_approval.Linked_and_allowed
  | ( Slack_sender_access.Not_linked
    | Slack_sender_access.Linked_not_allowed (_ : Slack_sender_access.refusal)
    | Slack_sender_access.Zone_uncertain (_ : Authz_zone.uncertain)
    | Slack_sender_access.No_access_environment ) as refused ->
    Slack_tool_approval.Not_allowed
      ("the presser's Slack account does not act for a person who may change the Keeper: "
       ^ Slack_sender_access.decision_code refused)

let submit_event ~app ?deliver ?binding ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ?set_suggested_prompts
    ?download_file ?approval_registry ?approval_late_store
    ?approval_trigger_policy ?approval_operator_keeper_authorized
    ?edit_message ?post_ephemeral ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  let download_file =
    match download_file with
    | Some f -> fun ~timeout_sec:_ ~token ~url ~max_bytes -> f ~token ~url ~max_bytes
    | None ->
      fun ~timeout_sec ~token ~url ~max_bytes ->
        Slack_rest_client.download_private_file ~clock ~timeout_sec ~token ~url
          ~max_bytes ()
  in
  let post_ephemeral =
    match post_ephemeral with
    | Some fn -> fn
    | None -> default_post_ephemeral ~app ~clock
  in
  let ev = resolve_event_identity ?user_directory ev in
  let ev = remember_resolved_names ~base_dir ev in
  (* A direct message is found by the workspace its own Events API wrapper
     names, not by [team_id] from [auth.test]: that call may have failed at
     startup, and a direct message must still reach its Keeper. *)
  let submit ~channel_id ~conversation ~event_team_id ~event_id ~user_id ~thread_ts
      ~sender_team_id =
    (* A thread reply arrives with its binding already resolved, so the
       Keeper that joined the thread is the Keeper that gets the turn. *)
    let resolved =
      match binding with
      | Some chosen -> Ok chosen
      | None -> choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id
    in
    let admit resolved_binding =
      let ev =
        match resolved_binding with
        | None -> ev (* unbound: [accept_inbound] drops it unread *)
        | Some resolution ->
          rewrite_event_mentions ?user_directory ?bot_user_id
            ~keeper_name:resolution.State.keeper_name ev
      in
      match
        accept_event ~app ~context_cache ~resolved_binding
          ~dispatch_for_delivery ~download_file ~clock ~base_dir ~team_id ev
      with
      | None -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
      | Some accepted ->
        let* receipt = match accepted.attention_event_id with
          | Error detail -> ingress_refusal detail
          | Ok original ->
            let* route = original_route original in
            match route with
            | Triggered_route ->
              (* The triggered row is in the log now, whatever the receipt
                 below says, so the joined-thread table takes it now too. *)
              remember_joined_thread ~base_dir ~keeper_name:accepted.keeper_name ev;
              accepted_receipt accepted
            | Ambient_route ->
              (match ev with
               | Gw.Message_create {user_id;thread_ts;_} | Gw.App_mention {user_id;thread_ts;_} ->
                 finish_ambient_original ~base_dir ~keeper_name:accepted.keeper_name
                   ~matched:accepted.matched ~conversation ~team_id
                   ~channel_id ~thread_ts ~ts:event_id ~user_id original
               | Gw.Reaction_added _ | Gw.Agent_session_stopped _
               | Gw.Feedback_given _ | Gw.Tool_approval_action _
               | Gw.App_home_opened _ | Gw.App_context_changed _
               | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ ->
                 ingress_refusal "expected original Slack message")
        in
        (match receipt with
         | Gw.Intentionally_ignored _ -> ()
         | Gw.Durable_accepted ->
           (match accepted.attention_event_id with
            | Ok original ->
              (match original_route original with
               | Ok Ambient_route | Error _ -> ()
               | Ok Triggered_route ->
           let lane = Connector_ingress_lane.Keeper_lane accepted.keeper_name in
           let ingress_event_id = Connector_ingress_lane.{source="slack_triggered"; opaque_id=event_id} in
           let delivery = match deliver with Some deliver -> deliver
             | None -> fun () -> deliver_inbound ~app ~clock accepted in
           (* The durable Keeper operation owns the actual reply. This lane
              only projects its status notice; failure is not lost ingress. *)
           match Connector_ingress_lane.submit ingress ~lane ~event_id:ingress_event_id delivery with
           | Ok () -> ()
           | Error error ->
             Log.Server.error "Slack status notice handoff failed after durable accept: %s"
               (Connector_ingress_lane.submit_error_to_string error))
            | Error _ -> ()));
        Ok receipt
    in
    match resolved with
    | Error reason ->
      Slack_observability.record_inbound_dispatch Slack_observability.Gate_error;
      let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
      Log.Server.error "Slack ingress binding unavailable channel=%s event=%s: %s" channel_id event_id detail;
      ingress_refusal detail
    | Ok No_row -> admit None
    | Ok (Chosen resolution) ->
      (match
         gate_sender ~ingress ~post_ephemeral ~keeper_name:resolution.State.keeper_name
           ~channel_id ~thread_ts ~event_id ~user_id ~sender_team_id
       with
       | Sender_admitted -> admit (Some resolution)
       | Sender_turned_away receipt -> receipt)
    | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  in
  match ev with
  | Gw.Message_create { bot_id = Some _; _ } ->
    ignore
      (accept_event ~app ~context_cache ~resolved_binding:None
         ~dispatch_for_delivery ~download_file ~clock ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Message_create
      { channel_id; ts; bot_id = None; conversation; team_id = event_team_id; user_id; thread_ts
      ; sender_team_id; _ } ->
    submit ~channel_id ~conversation ~event_team_id ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id
  | Gw.App_mention { channel_id; ts; user_id; thread_ts; sender_team_id; _ } ->
    (* Slack sends app_mention only from conversations the app was invited
       to; a direct message arrives as message.im instead. *)
    submit ~channel_id ~conversation:None ~event_team_id:None ~event_id:ts ~user_id ~thread_ts
      ~sender_team_id
  | Gw.Agent_session_stopped { channel_id; thread_ts; event_ts; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_stopped;
    stop_agent_session ~app ~base_dir ~channel_id ~thread_ts ~pressed_at:event_ts
      ~event_team_id
  | Gw.Feedback_given { feedback; channel_id; message_ts; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Feedback_given;
    (* Counted, not stored: only operator metrics read a rating (RFC
       a-slack-app-is-one-keepers-agent §3.5). A bot can post buttons with
       any value, so a rating counts only for the Keeper the channel belongs
       to, found the way a session stop finds it. *)
    (match choose_session_keeper ~app ~channel_id ~team_id:event_team_id with
     | Error reason ->
       let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
       Log.Server.error "Slack feedback binding unavailable channel=%s: %s" channel_id detail;
       ingress_refusal detail
     | Ok No_row -> Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
     | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
     | Ok (Chosen resolution)
       when not (String.equal resolution.State.keeper_name feedback.keeper_name) ->
       Log.Server.warn
         "Slack feedback not counted: it names keeper=%s but channel=%s belongs to %s"
         feedback.keeper_name channel_id resolution.State.keeper_name;
       Ok (Gw.Intentionally_ignored Gw.Observational_event)
     | Ok (Chosen _) ->
       Slack_observability.record_feedback feedback;
       Log.Server.info "Slack feedback keeper=%s turn=%s rating=%s channel=%s message=%s"
         feedback.keeper_name
         (Ids.Turn_ref.to_string feedback.turn)
         (Slack_feedback.rating_label feedback.rating)
         channel_id message_ts;
       Ok (Gw.Intentionally_ignored Gw.Observational_event))
  | Gw.Tool_approval_action
      { channel_id; message_ts; thread_ts; user_id; keeper_name; approval_id
      ; decision; team_id = event_team_id; user_team_id } ->
    let approval_registry =
      match approval_registry with
      | Some registry -> registry
      | None -> Keeper_tool_approval_registry.shared ()
    in
    let approval_late_store =
      match approval_late_store with
      | Some store -> store
      | None -> Keeper_late_approval.shared ()
    in
    let trigger_policy =
      match approval_trigger_policy with
      | Some policy -> policy
      | None -> current_trigger_policy ()
    in
    let operator_keeper_authorized =
      match approval_operator_keeper_authorized with
      | Some authorized -> authorized
      | None ->
        Keeper_access.check_in_process
          ~caller:Keeper_access.Operator_keeper_turn
          ~scope:Keeper_access_scope.Private_mutate
          ~keeper:keeper_name
    in
    let edit_message =
      match edit_message with
      | Some fn -> fn
      | None -> default_edit_message ~app ~clock
    in
    let presser = tool_approval_presser ~keeper_name ~user_team_id ~user_id in
    handle_tool_approval_action ~app ~ingress ~clock ~base_dir
      ~approval_registry ~approval_late_store ~trigger_policy ~presser
      ~operator_keeper_authorized ~edit_message ~post_ephemeral ~channel_id
      ~message_ts ~thread_ts ~user_id ~keeper_name ~approval_id ~decision
      ~event_team_id
  | Gw.App_home_opened { channel_id; user_id; tab; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_home_opened;
    let cache_team_id =
      effective_team_id ~app ~event_team_id ~gateway_team_id:team_id
    in
    if String.equal tab "messages" || context_entities <> [] then
      Slack_context_cache.update context_cache ~app:(slack_app_of app)
        ~team_id:cache_team_id ~user_id context_entities;
    Log.Server.info "Slack app_home_opened tab=%s channel=%s user=%s context_entities=%d"
      tab channel_id user_id (List.length context_entities);
    if String.equal tab "messages"
       && not (String.equal (String.trim channel_id) "")
    then
      schedule_suggested_prompts ~app ?set_suggested_prompts ~ingress ~clock
        ~base_dir ~channel_id ~team_id:cache_team_id ~context_entities ();
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.App_context_changed { user_id; context_entities; team_id = event_team_id } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.App_context_changed;
    let cache_team_id =
      effective_team_id ~app ~event_team_id ~gateway_team_id:team_id
    in
    Slack_context_cache.update context_cache ~app:(slack_app_of app)
      ~team_id:cache_team_id ?user_id context_entities;
    Log.Server.debug "Slack app_context_changed user=%s entities=%s"
      (Option.value user_id ~default:"(none)")
      (String.concat ", " (List.map Gw.format_app_context_entity context_entities));
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Agent_session_title_changed { channel_id; thread_ts; title; team_id = _ } ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Control
      Slack_observability.Agent_session_title_changed;
    Log.Server.info "Slack agent_session_title_changed channel=%s thread=%s title=%S"
      channel_id thread_ts title;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Reaction_added _ | Gw.Ignored_event _ ->
    ignore
      (accept_event ~app ~context_cache ~resolved_binding:None
         ~dispatch_for_delivery ~download_file ~clock ~base_dir ~team_id ev);
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

(* Ambient lane recording: a bound-channel message that failed the trigger
   policy is still conversation the keeper sits in. Persist durable attention
   plus a single user line, commit the exact event as a durable
   [Connector_attention] stimulus, then offer a best-effort wake hint — no
   dispatch, no turn. Unbound channels drop, as on the dispatch path. *)
let handle_ambient ~app ~recover_triggered ?binding ?user_directory ?bot_user_id ~base_dir
    ~team_id ~channel_id ~thread_ts ~user_id ~user_name ~text ~files ~ts
    ~parent_user_id ~mentioned_user_ids ~mentions_bot ~conversation ~event_team_id () =
  let resolved =
    match binding with
    | Some chosen -> Ok chosen
    | None -> choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id
  in
  match resolved with
  | Error reason ->
    Slack_observability.record_ambient Slack_observability.Ambient_binding_store_error;
    ingress_refusal (Channel_gate_binding_store.binding_store_error_to_string reason)
  | Ok No_row ->
    Slack_observability.record_ambient Slack_observability.Ambient_dropped_unbound;
    Ok (Gw.Intentionally_ignored Gw.Unbound_channel)
  | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
  | Ok (Chosen resolution) ->
    let keeper_name = resolution.State.keeper_name in
    let text =
      Gw.text_with_files
        ~text:(rewrite_mentions ?user_directory ?bot_user_id ~keeper_name text)
        ~files
    in
    if String.equal (String.trim text) "" then begin
      Slack_observability.record_ambient Slack_observability.Ambient_dropped_empty;
      Ok (Gw.Intentionally_ignored Gw.Empty_message)
    end else if String.length text > Channel_gate.max_content_length () then begin
      Slack_observability.record_ambient Slack_observability.Ambient_dropped_too_long;
      Ok (Gw.Intentionally_ignored Gw.Oversized_message)
    end else
      let channel_name = resolve_channel_name ~base_dir ~token:(gateway_bot_token app) ~channel_id in
      let* original = record_external_attention ~base_dir ~keeper_name ~team_id ~channel_id
        ~activity_team_id:(effective_team_id ~app ~event_team_id ~gateway_team_id:team_id)
        ~channel_name ~thread_ts ~ts ~user_id ~user_name ~content:text ~mentions_bot
        ~route:"ambient" ~urgency:Keeper_external_attention.Ambient
        |> Result.map_error (fun detail -> Gw.Retryable_refusal detail) in
      let* _ = restore_original_source ~keeper_name ~team_id ~channel_id ~thread_ts ~ts ~user_id original in
      let* route = original_route original in
      match route with
      | Ambient_route ->
        finish_ambient_original ~base_dir ~keeper_name ~matched:resolution.State.matched
          ~conversation ~team_id ~channel_id ~thread_ts ~ts ~user_id original
      | Triggered_route ->
        recover_triggered ~conversation ~event_team_id ~parent_user_id ~mentioned_user_ids
          original

let on_ambient ~app ~recover_triggered ?binding ?team_id ?user_directory ?bot_user_id ~base_dir
    (ev : Gw.slack_event) =
  record_event_workspace app team_id;
  match ev with
  | Gw.Message_create {channel_id; thread_ts; user_id; user_name; text; ts; parent_user_id;
      mentioned_user_ids; mentions_bot; bot_id=None; files; conversation; team_id=event_team_id;
      sender_team_id = _; context_entities = _} ->
    handle_ambient ~app ~recover_triggered ?binding ?user_directory ?bot_user_id ~base_dir ~team_id
      ~channel_id ~thread_ts ~user_id ~user_name ~text ~files ~ts ~parent_user_id
      ~mentioned_user_ids ~mentions_bot ~conversation ~event_team_id ()
  | Gw.Message_create {bot_id=Some _;_} | Gw.App_mention _ ->
    Ok (Gw.Intentionally_ignored Gw.Bot_echo)
  | Gw.Agent_session_stopped _ | Gw.Feedback_given _ | Gw.Tool_approval_action _
  | Gw.App_home_opened _ | Gw.App_context_changed _
  | Gw.Agent_session_title_changed _ ->
    (* Unreachable: the FSM emits control/observational events on the triggered
       lane only. *)
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Reaction_added _ ->
    Slack_observability.record_gateway_event ~route:Slack_observability.Ambient
      Slack_observability.Reaction_added;
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
  | Gw.Ignored_event _ -> Ok (Gw.Intentionally_ignored Gw.Observational_event)

let submit_ambient_event ~app ?binding ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ingress
    ~dispatch_for_delivery ~clock ~base_dir ev =
  let ev = resolve_event_identity ?user_directory ev in
  let ev = remember_resolved_names ~base_dir ev in
  (* The original's stored surface names its channel but not whether it was a
     direct message, nor the workspace its wrapper named. The event that came
     back is the same Slack message (same channel and ts, checked by
     [restore_original_source]), so it answers both: a DM stays a DM, keeps its
     [Direct_message] urgency, and is found again by the row that admitted it. *)
  let recover_triggered ~conversation ~event_team_id ~parent_user_id ~mentioned_user_ids
      (original : Keeper_external_attention.item) =
    match original.conversation.surface, original.actor.actor_id, original.external_message with
    | Surface_ref.Slack surface, Some user_id, Some message ->
      let* _, mentions_bot = restore_original_source ~keeper_name:original.keeper_name
        ~team_id:surface.team_id ~channel_id:surface.channel_id ~thread_ts:surface.thread_ts
        ~ts:message.message_id ~user_id original in
      let recovered_context_entities, recovered_files, recovered_sender_team_id =
        match ev with
        | Gw.Message_create { context_entities; files; sender_team_id; _ } ->
          (context_entities, files, sender_team_id)
        | Gw.App_mention { files; sender_team_id; _ } -> ([], files, sender_team_id)
        | Gw.Reaction_added _ | Gw.Agent_session_stopped _
        | Gw.Feedback_given _ | Gw.Tool_approval_action _
        | Gw.App_home_opened _ | Gw.App_context_changed _
        | Gw.Agent_session_title_changed _ | Gw.Ignored_event _ -> ([], [], None)
      in
      let original_event = Gw.Message_create {channel_id=surface.channel_id;
        thread_ts=surface.thread_ts; user_id; user_name=original.actor.display_name;
        text=original.content_preview; ts=message.message_id; parent_user_id;
        mentioned_user_ids; mentions_bot; bot_id=None; files=recovered_files; conversation;
        team_id=event_team_id; sender_team_id=recovered_sender_team_id;
        context_entities=recovered_context_entities} in
      submit_event ~app ?binding ?team_id:surface.team_id ~context_cache ingress
        ~dispatch_for_delivery ~clock ~base_dir original_event
    | (Surface_ref.Slack _ | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
      | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _), (Some _ | None), (Some _ | None) ->
      ingress_refusal "original triggered source has no complete Slack route"
  in
  on_ambient ~app ~recover_triggered ?binding ?team_id ?user_directory ?bot_user_id ~base_dir ev
;;

(* A person's reply in a channel thread that does not mention this app's bot
   (RFC a-keeper-has-its-own-slack-app §3.5). It is a turn when the
   channel's Keeper has joined the thread (this app's bot opened it, or the
   Keeper received a turn in it) and the reply mentions no other app's bot.
   Otherwise it is ambient, which still wakes the Keeper. The Keeper is
   chosen once and both paths use it. *)
let submit_thread_message ~app ?deliver ?team_id ?user_directory ?bot_user_id
    ?(context_cache = default_context_cache) ingress
    ~dispatch_for_delivery ~clock ~base_dir (ev : Gw.slack_event) =
  match ev with
  | Gw.Message_create
      { channel_id; thread_ts = Some root_ts; parent_user_id; mentioned_user_ids; conversation
      ; team_id = event_team_id; bot_id = None; ts; _ } -> (
    match choose_keeper ~app ~channel_id ~conversation ~team_id:event_team_id with
    | Error reason ->
      Slack_observability.record_inbound_dispatch Slack_observability.Gate_error;
      let detail = Channel_gate_binding_store.binding_store_error_to_string reason in
      Log.Server.error "Slack ingress binding unavailable channel=%s event=%s: %s" channel_id ts detail;
      ingress_refusal detail
    | Ok No_row ->
      submit_event ~app ?deliver ~binding:No_row ?team_id ?user_directory ?bot_user_id
        ~context_cache ingress ~dispatch_for_delivery ~clock ~base_dir ev
    | Ok (Row_names_own_app_keeper resolution) -> drop_row_for_own_app_keeper resolution
    | Ok (Chosen resolution as binding) ->
      let opened_by_this_bot =
        match bot_user_id, parent_user_id with
        | Some bot, Some parent -> String.equal bot parent
        | Some _, None | None, (Some _ | None) -> false
      in
      (* RFC a-keeper-has-its-own-slack-app §3.5: a reply that mentions
         another app's bot is for that app's Keeper; here it is ambient. *)
      let addressed_elsewhere =
        List.exists
          (fun user_id -> Slack_apps.bot_of_another_app (slack_app_of app) ~user_id)
          mentioned_user_ids
      in
      let* joined =
        if addressed_elsewhere then Ok false
        else if opened_by_this_bot then Ok true
        else
          Server_slack_joined_threads.joined ~base_dir ~keeper_name:resolution.State.keeper_name
            { channel_id; root_ts }
          |> Result.map_error (fun detail -> Gw.Retryable_refusal detail)
      in
      if joined then
        submit_event ~app ?deliver ~binding ?team_id ?user_directory ?bot_user_id
          ~context_cache ingress ~dispatch_for_delivery ~clock ~base_dir ev
      else
        submit_ambient_event ~app ~binding ?team_id ?user_directory ?bot_user_id
          ~context_cache ingress ~dispatch_for_delivery ~clock ~base_dir ev)
  | Gw.Message_create { thread_ts = None; _ }
  | Gw.Message_create { bot_id = Some _; _ }
  | Gw.App_mention _ | Gw.Reaction_added _ | Gw.Agent_session_stopped _
  | Gw.Feedback_given _ | Gw.Tool_approval_action _ | Gw.App_home_opened _
  | Gw.App_context_changed _ | Gw.Agent_session_title_changed _
  | Gw.Ignored_event _ ->
    (* Unreachable: the FSM hands over only a person's channel thread reply
       ([Slack_gateway_state.Emit_thread_message]). *)
    Log.Server.error "Slack thread lane got an event that is not a person's thread reply";
    Ok (Gw.Intentionally_ignored Gw.Observational_event)
;;

(* The shared app's own identity, for mention detection and for writing the
   bot's own mention as the bound Keeper's name. It runs in the gateway's
   fiber before the socket opens, so a retry holds back only this gateway.
   Without an identity the app still opens: [app_mention] events still
   trigger (a mention by construction); plain-message mention detection on
   the [message] event degrades, and the bot's mention keeps its Slack name. *)
(* Each app's own name cache: author ids resolve through [users.info] with
   that app's bot token (issue #28376), bounded by the gateway clock. *)
let user_directory_of ~clock ~bot_token =
  Slack_user_directory.create
    ~fetch:(fun ~user_id -> Slack_rest_client.users_info ~clock ~token:bot_token ~user_id ())
    ~now:Unix.gettimeofday (* NDT-OK: cache-expiry clock only *)
    ()

let resolve_shared_identity ~clock ~gateway_base_path =
  match Env_config_slack.bot_token_opt () with
  | None ->
    Log.Server.warn
      "SLACK_BOT_TOKEN unset; Slack plain-message mention \
       detection disabled (app_mention still triggers)";
    None, None, None
  | Some bot_token ->
    (* Inbound identity rendering (issue #28376) shares the bot token:
       the directory resolves author ids to display labels through
       users.info, bounded by the same gateway clock. *)
    let user_directory = Some (user_directory_of ~clock ~bot_token) in
    (match
       Server_slack_open_call.until_settled ~what:"auth.test" ~sleep:(Eio.Time.sleep clock)
         ~call:(fun () -> Slack_rest_client.auth_test ~clock ~token:bot_token ())
     with
     | Ok { user_id; team_id; team_name; bot_id = _ } ->
       State.record_ready ~bot_user_id:user_id;
       Option.iter State.record_workspace_id team_id;
       (match team_id, team_name with
        | Some id, Some name ->
          Keeper_connector_names.remember ~base_dir:gateway_base_path
            ~connector:State.channel ~scope:Keeper_connector_names.Server
            ~id ~name ()
        | Some _, None | None, (Some _ | None) -> ());
       Log.Server.info "Slack auth.test ok (bot_user_id=%s)"
         user_id;
       Some user_id, team_id, user_directory
     | Error error ->
       Log.Server.warn
         "Slack auth.test failed (%s); proceeding without \
          bot_user_id"
         (Slack_app.call_error_to_string error);
       None, None, user_directory)

(* A Keeper's own app reads its bot before it opens (RFC
   a-keeper-has-its-own-slack-app §3.3 step 2): [auth.test] for the bot user,
   workspace and bot id, then [bots.info] for the app the bot token belongs
   to. A failure that may pass is retried in the app's own fiber. *)
let keeper_bot_identity ~clock ~bot_token =
  let sleep = Eio.Time.sleep clock in
  let* auth =
    Server_slack_open_call.until_settled ~what:"auth.test" ~sleep ~call:(fun () ->
      Slack_rest_client.auth_test ~clock ~token:bot_token ())
  in
  let missing field = Slack_app.Malformed_response ("auth.test named no " ^ field) in
  let* team_id = Option.to_result ~none:(missing "team_id") auth.team_id in
  let* bot_id = Option.to_result ~none:(missing "bot_id") auth.bot_id in
  let* bot_app_id =
    Server_slack_open_call.until_settled ~what:"bots.info" ~sleep ~call:(fun () ->
      Slack_rest_client.bots_info ~clock ~token:bot_token ~bot_id ())
  in
  Ok { Slack_app.bot_user_id = auth.user_id; team_id; bot_app_id }

module For_testing = struct
  let submit_event = submit_event
  let submit_ambient_event = submit_ambient_event
  let submit_thread_message = submit_thread_message
  let suggested_prompts_for_keeper = suggested_prompts_for_keeper
  let record_external_attention = record_external_attention ~activity_team_id:None
  let resolve_event_identity = resolve_event_identity
end

(* ---------------------------------------------------------------- *)
(* Start                                                            *)
(* ---------------------------------------------------------------- *)

let workspace_moved =
  "Slack gateway workspace changed; reconnect its owner before accepting events"

(* One app's socket. Its events reach the receiving sites with this app's
   Keeper choice, bot and token (RFC a-keeper-has-its-own-slack-app §3.3). *)
let run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
    ~app ~identity ~app_token ?team_id ?user_directory () =
  let bot_user_id =
    match (identity : Slack_socket_client.identity) with
    | Slack_socket_client.Shared_identity { bot_user_id } -> bot_user_id
    | Slack_socket_client.Keeper_identity { bot; _ } -> Some bot.Slack_app.bot_user_id
  in
  let with_config submit ev =
    let config = Mcp_server.workspace_config state in
    if not (String.equal config.Workspace.base_path gateway_base_path) then
      ingress_refusal workspace_moved
    else
      submit
        ~dispatch_for_delivery:(fun delivery ->
          Gate_keeper_backend.accept_connector ~delivery ~clock ~config)
        ~base_dir:config.base_path ev
  in
  Slack_socket_client.run ~sw ~env ~identity ~app_token ~trigger_policy:current_trigger_policy
    ~on_event:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_ambient:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_ambient_event ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ~on_thread_message:
      (with_config (fun ~dispatch_for_delivery ~base_dir ev ->
         submit_thread_message ~app ?team_id ?user_directory ?bot_user_id ~context_cache ingress
           ~dispatch_for_delivery ~clock ~base_dir ev))
    ()

type host_runtime = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  context_cache : Slack_context_cache.t;
  mutable ingress : Connector_ingress_lane.t option;
}

type supervisor = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  state : Mcp_server.server_state;
  ingress : Connector_ingress_lane.t;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  gateway_base_path : string;
  context_cache : Slack_context_cache.t;
}

exception Shared_gateway_stopped
exception Keeper_app_stopped

type fiber_controller = {
  generation : int;
  cancel : unit -> unit;
  done_p : unit Eio.Promise.t;
}

type supervisor_state =
  | Never_started
  | Running of supervisor
  | Stopped

let controller_mu = Stdlib.Mutex.create ()
let lifecycle_mu = Eio.Mutex.create ()
let host_runtime_ref : host_runtime option ref = ref None
let supervisor_state : supervisor_state ref = ref Never_started
let shared_controller : fiber_controller option ref = ref None
let keeper_controllers : (string, fiber_controller) Hashtbl.t = Hashtbl.create 8
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime.config_commit_order option ref = ref None

(* Serialize owner-domain lifecycle transitions ([start_gateways],
   [set_enabled], app reload, reconciliation and stop) without poisoning
   the mutex on exception or failing outside an Eio fiber in unit tests. *)
let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()

let detach_all_controllers_locked ~force_stopped =
  (if force_stopped then supervisor_state := Stopped
   else
     match !supervisor_state with
     | Running _ | Stopped -> supervisor_state := Stopped
     | Never_started -> ());
  let active_keepers =
    Hashtbl.fold (fun _ ctrl acc -> ctrl :: acc) keeper_controllers []
  in
  Hashtbl.clear keeper_controllers;
  let active_shared =
    match !shared_controller with
    | Some ctrl ->
      shared_controller := None;
      [ ctrl ]
    | None -> []
  in
  active_shared @ active_keepers

let release_host_runtime (host : host_runtime) =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      (match !host_runtime_ref with
       | Some current when current == host -> host_runtime_ref := None
       | Some _ | None -> ());
      match !supervisor_state with
      | Running current when current.sw == host.sw ->
        detach_all_controllers_locked ~force_stopped:true
      | Running _ | Never_started | Stopped -> [])
  in
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await [done_p]. *)
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_all_controllers () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:false)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers;
  List.iter (fun ctrl -> Eio.Promise.await ctrl.done_p) controllers

let cancel_all_controllers_nowait () =
  let controllers =
    Stdlib.Mutex.protect controller_mu (fun () ->
      detach_all_controllers_locked ~force_stopped:true)
  in
  List.iter (fun ctrl -> ctrl.cancel ()) controllers

let stop_shared_controller () =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = !shared_controller in
      shared_controller := None;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous

let stop_keeper_controller ~keeper_name =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = Hashtbl.find_opt keeper_controllers keeper_name in
      Hashtbl.remove keeper_controllers keeper_name;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous

let start_supervised_shared_gateway (sup : supervisor) ~app_token =
  if Option.is_some (Eio.Switch.get_error sup.sw) then ()
  else begin
    stop_shared_controller ();
    if Option.is_some (Eio.Switch.get_error sup.sw) then ()
    else begin
      State.clear_workspace_id ();
      Log.Server.info "starting in-process Slack gateway (policy=%s)"
        (Gw.trigger_policy_to_string (current_trigger_policy ()));
      let generation = Atomic.fetch_and_add next_controller_gen 1 + 1 in
      let stopped = Atomic.make false in
      let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
      let done_p, resolve_done = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let finish_once () =
        if Atomic.compare_and_set resolved false true then
          Eio.Promise.resolve resolve_done ()
      in
      let cancel () =
        Atomic.set stopped true;
        match Atomic.exchange cancel_fn None with
        | Some fn -> fn ()
        | None -> ()
      in
      let controller = { generation; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        shared_controller := Some controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match !shared_controller with
          | Some current when current.generation = generation ->
            shared_controller := None
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:sup.sw (fun () ->
          Fun.protect
            ~finally:(fun () ->
              clear_if_current ();
              finish_once ())
            (fun () ->
              if is_stopped () then ()
              else
                try
                  Eio.Switch.run (fun child_sw ->
                    Eio.Switch.on_release child_sw (fun () -> Atomic.set cancel_fn None);
                    Atomic.set cancel_fn
                      (Some
                         (fun () ->
                            match Eio.Switch.get_error child_sw with
                            | Some _ -> ()
                            | None -> Eio.Switch.fail child_sw Shared_gateway_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Shared_gateway_stopped;
                    (* Yield after wiring the child switch so hot-enable callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Shared_gateway_stopped
                    else begin
                      try
                        let bot_user_id, team_id, user_directory =
                          resolve_shared_identity ~clock:sup.clock
                            ~gateway_base_path:sup.gateway_base_path
                        in
                        if not (is_stopped ()) then
                          run_gateway ~sw:child_sw ~env:sup.env ~state:sup.state
                            ~ingress:sup.ingress ~clock:sup.clock
                            ~gateway_base_path:sup.gateway_base_path
                            ~context_cache:sup.context_cache
                            ~app:Shared_gateway
                            ~identity:(Slack_socket_client.Shared_identity { bot_user_id })
                            ~app_token ?team_id ?user_directory ()
                      with
                      | Eio.Cancel.Cancelled _ as e -> raise e
                      | exn ->
                        if not (is_stopped ()) then
                          Log.Server.error "in-process Slack gateway crashed: %s"
                            (Printexc.to_string exn)
                    end)
                with
                | Shared_gateway_stopped ->
                  Log.Server.info "stopped in-process Slack gateway"
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Shared_gateway_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped in-process Slack gateway"
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end

let run_keeper_gateway_on_switch ~is_stopped ~sw ~env ~state ~ingress ~clock
    ~gateway_base_path ~context_cache
    (keeper_name, (tokens : Server_slack_keeper_apps.tokens)) =
  let slack_app = Slack_app.Keeper_app { keeper_name } in
  Log.Server.info "starting the Slack app of keeper=%s" keeper_name;
  try
    match keeper_bot_identity ~clock ~bot_token:tokens.bot_token with
    | Error error ->
      if not (is_stopped ()) then begin
        (* RFC §3.3: a failure that does not pass closes the app. *)
        Slack_apps.set_connection slack_app (Gw.Failed (Slack_app.Rejected error));
        Log.Server.error "Slack app of keeper=%s closed before opening: %s" keeper_name
          (Slack_app.call_error_to_string error)
      end
    | Ok bot ->
      if not (is_stopped ()) then begin
        Slack_apps.set_workspace_id slack_app (Some bot.team_id);
        run_gateway ~sw ~env ~state ~ingress ~clock ~gateway_base_path ~context_cache
          ~app:(Keeper_gateway { keeper_name; team_id = bot.team_id; bot_token = tokens.bot_token })
          ~identity:(Slack_socket_client.Keeper_identity { keeper_name; bot })
          ~app_token:tokens.app_token ~team_id:bot.team_id
          ~user_directory:(user_directory_of ~clock ~bot_token:tokens.bot_token) ()
      end
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn ->
    if not (is_stopped ()) then begin
      (* Nothing receives for this app any more: its status says so. *)
      Slack_apps.set_connection slack_app (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error "Slack app gateway of keeper=%s crashed: %s" keeper_name
        (Printexc.to_string exn)
    end

let start_supervised_keeper_gateway (sup : supervisor)
    (keeper_name, (tokens : Server_slack_keeper_apps.tokens)) =
  if Option.is_some (Eio.Switch.get_error sup.sw) then ()
  else begin
    stop_keeper_controller ~keeper_name;
    if Option.is_some (Eio.Switch.get_error sup.sw) then ()
    else begin
      let generation = Atomic.fetch_and_add next_controller_gen 1 + 1 in
      let stopped = Atomic.make false in
      let cancel_fn : (unit -> unit) option Atomic.t = Atomic.make None in
      let done_p, resolve_done = Eio.Promise.create () in
      let resolved = Atomic.make false in
      let finish_once () =
        if Atomic.compare_and_set resolved false true then
          Eio.Promise.resolve resolve_done ()
      in
      let cancel () =
        Atomic.set stopped true;
        match Atomic.exchange cancel_fn None with
        | Some fn -> fn ()
        | None -> ()
      in
      let controller = { generation; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        Hashtbl.replace keeper_controllers keeper_name controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match Hashtbl.find_opt keeper_controllers keeper_name with
          | Some current when current.generation = generation ->
            Hashtbl.remove keeper_controllers keeper_name
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:sup.sw (fun () ->
          Fun.protect
            ~finally:(fun () ->
              clear_if_current ();
              finish_once ())
            (fun () ->
              if is_stopped () then ()
              else
                try
                  Eio.Switch.run (fun child_sw ->
                    Eio.Switch.on_release child_sw (fun () -> Atomic.set cancel_fn None);
                    Atomic.set cancel_fn
                      (Some
                         (fun () ->
                            match Eio.Switch.get_error child_sw with
                            | Some _ -> ()
                            | None -> Eio.Switch.fail child_sw Keeper_app_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    (* Yield after wiring the child switch so hot-reload callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Keeper_app_stopped;
                    run_keeper_gateway_on_switch ~is_stopped ~sw:child_sw ~env:sup.env
                      ~state:sup.state ~ingress:sup.ingress ~clock:sup.clock
                      ~gateway_base_path:sup.gateway_base_path
                      ~context_cache:sup.context_cache (keeper_name, tokens))
                with
                | Keeper_app_stopped ->
                  Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Keeper_app_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped the Slack app of keeper=%s" keeper_name
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end

let reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token =
  match Env_config_slack.unavailable_reason () with
  | Some reason ->
    stop_keeper_controller ~keeper_name;
    Error reason
  | None ->
    stop_keeper_controller ~keeper_name;
    let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
    match current with
    | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      let gateway_base_path = (Mcp_server.workspace_config state).Workspace.base_path in
      start_supervised_keeper_gateway { sup with state; gateway_base_path }
        (keeper_name, { Server_slack_keeper_apps.app_token; bot_token });
      Ok ()
    | Never_started ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      Log.Server.info
        "Slack app of keeper=%s updated in state without an active gateway supervisor"
        keeper_name;
      Ok ()
    | Running _ | Stopped ->
      Slack_apps.upsert_keeper_app ~keeper_name (Slack_apps.Starting { bot_token });
      Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name })
        (Gw.Failed Slack_app.Gateway_unavailable);
      Log.Server.error
        "Slack app of keeper=%s saved, but gateway supervisor is stopped or unavailable"
        keeper_name;
      Error
        "Slack gateway supervisor is unavailable; app configuration was saved \
         but its live socket could not be started"

let reload_keeper_app ~state ~keeper_name ~app_token ~bot_token =
  (* [sup.sw] and each Keeper's [child_sw] belong to the owner domain, while
     HTTP routes may execute on the isolated serving domain. Dispatch switch
     operations onto the owner domain and await prior fiber teardown before
     updating [Slack_apps] and spawning the replacement fiber. *)
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token))

let stop_keeper_app ~keeper_name =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_keeper_controller ~keeper_name;
      Slack_apps.remove_keeper_app ~keeper_name))

let reconcile_rows_remain_keeper_apps_locked ~state =
  if
    Slack_apps.discovery_pending ()
    || Option.is_some (Slack_apps.find Slack_app.Shared).Slack_apps.startup_error
    || Option.is_some (Env_config_slack.unavailable_reason ())
  then ()
  else
    let rows_remain_keepers =
      List.filter_map
        (fun (snap : Slack_apps.keeper_app_snapshot) ->
           match snap.entry with
           | Slack_app.Not_started
               (Slack_app.Rows_remain { channels; direct_messages }) ->
             Some (snap.keeper_name, channels, direct_messages)
           | Slack_app.Not_started (Slack_app.Refused (Slack_app.Rows_unreadable _)) ->
             (* Retry only binding-read failures. Any remaining row replaces
                the stale error, and an empty result continues to app loading. *)
             Some (snap.keeper_name, [], [])
           | Slack_app.Not_started
               (Slack_app.Refused
                  ( Slack_app.Invalid_file _ | Slack_app.Missing_token _
                  | Slack_app.Same_token_as _ ))
           | Slack_app.Started _ ->
             None)
        (Slack_apps.snapshot ()).keepers
    in
    match rows_remain_keepers with
    | [] -> ()
    | _ :: _ ->
      let config = Mcp_server.workspace_config state in
      let base_path = config.Workspace.base_path in
      let shared =
        { Server_slack_keeper_apps.shared_app_token = Env_config_slack.app_token_opt ()
        ; shared_bot_token = Env_config_slack.bot_token_opt ()
        }
      in
      (match Server_slack_keeper_apps.declared_keeper_names config with
       | Error detail ->
         Log.Server.warn
           "skipping Slack rows_remain reconciliation because Keeper names could not be read: %s"
           detail
       | Ok declared_keepers ->
         List.iter
           (fun (keeper_name, prev_channels, prev_direct_messages) ->
              if not (List.exists (String.equal keeper_name) declared_keepers) then (
                Slack_apps.remove_keeper_app ~keeper_name;
                Log.Server.info
                  "removed stale Slack rows_remain entry for undeclared keeper=%s"
                  keeper_name)
              else
                match Server_slack_keeper_apps.binding_rows_for ~keeper_name with
                | Error err ->
                  Slack_apps.upsert_keeper_app ~keeper_name
                    (Slack_apps.Not_starting
                       (Slack_app.Refused (Slack_app.Rows_unreadable err)))
                | Ok { Server_slack_keeper_apps.channels; direct_messages }
                  when not (List.is_empty channels && List.is_empty direct_messages) ->
                  if
                    not
                      (List.equal String.equal channels prev_channels
                       && List.equal String.equal direct_messages prev_direct_messages)
                  then
                    Slack_apps.upsert_keeper_app ~keeper_name
                      (Slack_apps.Not_starting
                         (Slack_app.Rows_remain { channels; direct_messages }))
                | Ok _ ->
                  let path = Slack_apps.app_file ~base_path ~keeper_name in
                  (match Server_slack_keeper_apps.read_app_file_if_present path with
                   | Ok None -> Slack_apps.remove_keeper_app ~keeper_name
                   | Error refusal ->
                     Slack_apps.upsert_keeper_app ~keeper_name
                       (Slack_apps.Not_starting (Slack_app.Refused refusal))
                   | Ok (Some ({ Server_slack_keeper_apps.app_token; bot_token } as tokens)) ->
                     (match
                        Server_slack_keeper_apps.find_duplicate_token ~base_path
                          ~shared ~except_keeper:keeper_name tokens
                      with
                      | Error detail ->
                        Slack_apps.upsert_keeper_app ~keeper_name
                          (Slack_apps.Not_starting
                             (Slack_app.Refused (Slack_app.Invalid_file detail)))
                      | Ok (Some other) ->
                        Slack_apps.upsert_keeper_app ~keeper_name
                          (Slack_apps.Not_starting
                             (Slack_app.Refused (Slack_app.Same_token_as other)))
                      | Ok None ->
                        (match reload_keeper_app_locked ~state ~keeper_name ~app_token ~bot_token with
                         | Ok () ->
                           Log.Server.info
                             "auto-started Slack app of keeper=%s after shared rows cleared"
                             keeper_name
                         | Error detail ->
                           Log.Server.warn
                             "Slack app of keeper=%s cleared rows_remain but could not start: %s"
                             keeper_name detail))))
           rows_remain_keepers)

let reconcile_rows_remain_keeper_apps ~state =
  (* File reads may yield. Keep the snapshot and every app update under the
     lifecycle lock, and finish before the route releases its CRUD lock. *)
  Eio_context.run_on_owner_domain_joined (fun () ->
    with_lifecycle_lock (fun () -> reconcile_rows_remain_keeper_apps_locked ~state))

let reload_shared_credentials () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_shared_controller ();
      Slack_apps.reset_shared_app ();
      match Env_config_slack.connector_state () with
      | Env_config_slack.Disabled | Env_config_slack.Invalid_configuration _ ->
        Ok ()
      | Env_config_slack.Enabled ->
        (match Env_config_slack.app_token_opt () with
         | None ->
           Log.Server.info
             "shared Slack app credentials cleared; shared Slack gateway stopped";
           Ok ()
         | Some app_token ->
           let current = Stdlib.Mutex.protect controller_mu (fun () -> !supervisor_state) in
           (match current with
            | Running sup when Option.is_none (Eio.Switch.get_error sup.sw) ->
              start_supervised_shared_gateway sup ~app_token;
              Ok ()
            | Never_started ->
              Ok ()
            | Running _ | Stopped ->
              Error
                "Slack gateway supervisor is unavailable; shared credentials were saved \
                 but the shared socket could not be started"))))
(* RFC a-keeper-has-its-own-slack-app §3.1, §3.7: what each app file becomes,
   once per start. Each app that does not start says why in the log and in
   the connector's error ({!Slack_apps.keeper_app_problems}). *)
let load_keeper_apps ~state =
  let shared =
    { Server_slack_keeper_apps.shared_app_token = Env_config_slack.app_token_opt ()
    ; shared_bot_token = Env_config_slack.bot_token_opt ()
    }
  in
  match Server_slack_keeper_apps.load ~config:(Mcp_server.workspace_config state) ~shared with
  | Error detail ->
    Slack_apps.set_keeper_apps ~folder_problems:[ Slack_apps.Folder_unread detail ] [];
    Log.Server.error "Slack app files unread; no Keeper app starts: %s" detail;
    []
  | Ok { decisions; stray_files } ->
    Slack_apps.set_keeper_apps
      ~folder_problems:(List.map (fun name -> Slack_apps.Stray_file name) stray_files)
      (List.map
         (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
            match decision with
            | Server_slack_keeper_apps.Stays_shared reason -> (keeper_name, Slack_apps.Not_starting reason)
            | Server_slack_keeper_apps.Starts { bot_token; _ } ->
              (keeper_name, Slack_apps.Starting { bot_token }))
         decisions);
    List.iter
      (fun name -> Log.Server.error "Slack app file %s names no Keeper; it is not opened" name)
      stray_files;
    List.filter_map
      (fun (keeper_name, (decision : Server_slack_keeper_apps.decision)) ->
         match decision with
         | Server_slack_keeper_apps.Stays_shared reason ->
           Log.Server.error "Slack app of keeper=%s not started: %s" keeper_name
             (Slack_app.not_started_to_string reason);
           None
         | Server_slack_keeper_apps.Starts tokens -> Some (keeper_name, tokens))
      decisions

let ensure_ingress (host : host_runtime) =
  match host.ingress with
  | Some ingress -> ingress
  | None ->
    let ingress =
      Connector_ingress_lane.create ~sw:host.sw
        ~on_failure:(fun failure ->
          Log.Server.error "Slack ingress callback failed lane=%s event=%s: %s"
            (Connector_ingress_lane.lane_to_string failure.lane)
            (Connector_ingress_lane.event_id_to_string failure.event_id)
            (Connector_ingress_lane.failure_reason_to_string failure.reason))
        ()
    in
    host.ingress <- Some ingress;
    ingress

let start_supervisor_for_host (host : host_runtime) =
  let shared_app_token = Env_config_slack.app_token_opt () in
  if Option.is_none shared_app_token then
    Log.Server.warn "SLACK_APP_TOKEN is unset; the shared Slack app is not started";
  Slack_apps.begin_keeper_app_load ();
  let keeper_apps =
    try load_keeper_apps ~state:host.state with
    | Eio.Cancel.Cancelled _ as e ->
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      raise e
    | exn ->
      let bt = Printexc.get_raw_backtrace () in
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      Printexc.raise_with_backtrace exn bt
  in
  (* One clock and supervisor for every gateway: bounds the opening calls,
     durable accept, outbound ACK sends, and live hot-reload fibers even
     when no app is configured yet at server startup. *)
  let ingress = ensure_ingress host in
  let gateway_base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
  let sup =
    { sw = host.sw
    ; env = host.env
    ; state = host.state
    ; ingress
    ; clock = host.clock
    ; gateway_base_path
    ; context_cache = host.context_cache
    }
  in
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Running sup);
  Option.iter
    (fun app_token -> start_supervised_shared_gateway sup ~app_token)
    shared_app_token;
  List.iter (start_supervised_keeper_gateway sup) keeper_apps

let set_enabled ?commit_order ~enabled () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      let superseded =
        match commit_order, !last_enabled_commit_order with
        | Some order, Some prev -> Runtime.compare_config_commit_order order prev < 0
        | Some _, None | None, (Some _ | None) -> false
      in
      if superseded then Ok ()
      else begin
        (match commit_order with
         | Some order -> last_enabled_commit_order := Some order
         | None -> ());
        if enabled then begin
          Env_config_slack.configure_connector Env_config_slack.Enabled;
          let host_opt =
            Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
          in
          match host_opt with
          | None ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
            Error "Slack gateway host switch is shutting down"
          | Some host -> (
            let base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
            match resolved_trigger_policy_for_base_path ~base_path with
            | Error error ->
              let detail = trigger_policy_load_error_to_string error in
              State.record_startup_error detail;
              Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
              Log.Server.error
                "Slack trigger-policy configuration rejected during hot-enable (%s)"
                detail;
              Error detail
            | Ok configured ->
              apply_trigger_policy ?commit_order configured;
              State.clear_startup_error ();
              let already_running =
                Stdlib.Mutex.protect controller_mu (fun () ->
                  match !supervisor_state with
                  | Running sup -> Option.is_none (Eio.Switch.get_error sup.sw)
                  | Never_started | Stopped -> false)
              in
              try
                if not already_running then start_supervisor_for_host host;
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Ok ()
              with
              | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
              | exn ->
                let detail = Printexc.to_string exn in
                cancel_all_controllers_nowait ();
                State.record_startup_error ("Slack gateway hot-enable failed: " ^ detail);
                Slack_apps.set_keeper_apps ~folder_problems:[] [];
                Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
                Error detail)
        end else begin
          Env_config_slack.configure_connector Env_config_slack.Disabled;
          stop_all_controllers ();
          Slack_apps.set_keeper_apps ~folder_problems:[] [];
          Slack_apps.reset_shared_app ();
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:Gate_connector_announce.slack;
          Ok ()
        end
      end))

let prepare_without_gateway ~state =
  (* stdio restores the same Owner queues, but runs no socket. Resolve
     shared routes and explicitly close apps that cannot receive hello. *)
  Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
  match Env_config_slack.connector_state () with
  | Disabled | Invalid_configuration _ ->
    Slack_apps.set_keeper_apps ~folder_problems:[] []
  | Enabled ->
    List.iter
      (fun (keeper_name, _) ->
        Slack_apps.set_connection (Slack_app.Keeper_app { keeper_name })
          (Gw.Failed Slack_app.Gateway_unavailable))
      (load_keeper_apps ~state)

let start_gateways ~sw ~env ~state =
  with_lifecycle_lock (fun () ->
    stop_all_controllers ();
    let clock = Eio.Stdenv.clock env in
    let context_cache = Slack_context_cache.create () in
    let host = { sw; env; state; clock; context_cache; ingress = None } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    let base_path = (Mcp_server.workspace_config state).Workspace.base_path in
    match resolved_trigger_policy_for_base_path ~base_path with
    | Error error ->
      let detail = trigger_policy_load_error_to_string error in
      Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
      Slack_apps.set_keeper_apps ~folder_problems:[] [];
      State.record_startup_error detail;
      Log.Server.error
        "Slack trigger-policy configuration rejected; gateway not \
         started (%s)"
        detail
    | Ok configured ->
      (* Publish configuration before disabled/token admission; transport state
         must not substitute a baseline for the operator's configured policy.
         Once for every app: the policy is not per app (RFC
         a-keeper-has-its-own-slack-app §3.3). *)
      apply_trigger_policy configured;
      State.clear_startup_error ();
      match Env_config_slack.connector_state () with
      | Invalid_configuration detail ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        State.record_startup_error detail;
        Log.Server.error "%s; Slack gateway not started" detail
      | Disabled ->
        Stdlib.Mutex.protect controller_mu (fun () -> supervisor_state := Stopped);
        Slack_apps.set_keeper_apps ~folder_problems:[] [];
        Log.Server.info "Slack connector disabled by [slack] enabled=false"
      | Enabled -> start_supervisor_for_host host)

let start ~sw ~env ~state =
  match start_gateways ~sw ~env ~state with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* The auxiliary supervisor isolates startup exceptions. Release any
       restored replies and settle pending discovery before returning the
       original cause to it. *)
    cancel_all_controllers_nowait ();
    State.record_startup_error "Slack gateway startup failed";
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Printexc.raise_with_backtrace exn backtrace
