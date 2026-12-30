module Audience = Slack_audience_laws

type look = Keeper_gate_types.destination_look

type slack_conversation =
  { name : string option
  ; kind : Audience.kind option
  ; members : int option
  ; other_organizations : bool option
  ; with_owner : bool option
  }

type t =
  | Masc
  | Speakers
  | Document of { open_link : bool option }
  | Slack of slack_conversation
  | Discord of
      { server : string option
      ; name : string option
      }
  | Mac_app of
      { app : string
      ; window : string
      }

let kind_name = function
  | Audience.Direct_message -> "direct_message"
  | Audience.Group_message -> "group_message"
  | Audience.Private_channel -> "private_channel"
  | Audience.Public_channel -> "public_channel"
;;

let to_yojson told =
  let at place facts = `Assoc (("place", `String place) :: List.concat facts) in
  let text = Json_util.string_field_if_present in
  let known name encode fact = Option.to_list (Option.map (fun it -> name, encode it) fact) in
  let yes_or_no it = `Bool it in
  match told with
  | Masc -> at "masc" []
  | Speakers -> at "speakers" []
  | Document { open_link } -> at "document" [ known "open_link" yes_or_no open_link ]
  | Slack { name; kind; members; other_organizations; with_owner } ->
    at
      Keeper_surface_post.slack_label
      [ text "name" name
      ; text "kind" (Option.map kind_name kind)
      ; known "members" (fun count -> `Int count) members
      ; known "other_organizations" yes_or_no other_organizations
      ; known "with_owner" yes_or_no with_owner
      ]
  | Discord { server; name } ->
    at Keeper_surface_post.discord_label [ text "server" server; text "name" name ]
  | Mac_app { app; window } -> at "mac_app" [ [ "app", `String app; "window", `String window ] ]
;;

let slack_conversation ~owner (said : Slack_rest_client.conversation_audience) =
  let answer =
    { Audience.is_im = said.im
    ; is_mpim = said.mpim
    ; is_private = said.private_
    ; is_ext_shared = said.ext_shared
    ; is_pending_ext_shared = said.pending_ext_shared
    }
  in
  let kind = Audience.kind_of answer in
  let with_owner =
    match kind, said.im_user_id with
    | Some Audience.Direct_message, (Some _ as other_side) ->
      Audience.with_owner String.equal answer other_side (owner ())
    | Some Audience.Direct_message, None
    | Some (Audience.Group_message | Audience.Private_channel | Audience.Public_channel), _
    | None, _ -> None
  in
  { name = Option.bind said.conversation_name Keeper_connector_names.sanitize_display_name
  ; kind
  ; members = said.num_members
  ; other_organizations = Audience.other_organizations answer
  ; with_owner
  }
;;

(* [None] also when the owner has registered no account, or the records cannot
   be read now. *)
let registered_owner ~environment ~keeper_name ~bot () =
  match Slack_sender_access.registered_owner (environment ()) ~keeper:keeper_name ~bot with
  | Ok (Some { Slack_sender_access.user_id; registration = (_ : string) }) -> Some user_id
  | Ok None | Error (_ : Authz_zone.uncertain) -> None
;;

let nowhere () = None
let told it = Some (to_yojson it)
let masc () = told Masc
let mac_app ~app ~window () = told (Mac_app { app; window })

(* The operator lets speech be heard in one of two ways: [voice.local_playback]
   opens the host's own speakers to the Keeper, or a voice server plays what it is
   sent. Any other speech is a clip in the conversation that a reader starts. *)
let speech ~keeper_name () =
  match Voice_config.load_detailed () with
  | Error why ->
    Log.Keeper.warn
      ~keeper_name
      "a judge is not told whether speech is heard: %s"
      (Voice_config.load_error_to_string why);
    None
  | Ok settings ->
    let plays_it_itself (endpoint : Voice_config.endpoint) =
      endpoint.enabled
      &&
      match Voice_runtime_overlay.speaker_of_endpoint endpoint with
      | By_mcp_tool -> true
      | Over_http | By_command | Does_not_speak -> false
    in
    let endpoints =
      match settings.tts with
      | Some tts -> tts.endpoints
      | None -> []
    in
    if Voice_config.local_playback_enabled_for_agent settings keeper_name
       || List.exists plays_it_itself endpoints
    then told Speakers
    else told Masc
;;

(* A judge that read why Slack could not say asked a person about calls that it
   lets run when it reads nothing (6 of 24, measured on 2026-12-26). An app that
   may not read its channels never gets an answer, so the reason is for the
   operator. *)
let slack_using ~environment ~read ~keeper_name ~channel_id () =
  let answer =
    let open Result.Syntax in
    let* bot, token =
      Slack_apps.keeper_bot_for ~keeper_name |> Result.map_error Slack_app.token_error_to_string
    in
    let* said =
      read ~token ~channel_id
      |> Result.map_error (Format.asprintf "%a" Slack_rest_client.pp_error)
    in
    let owner = registered_owner ~environment ~keeper_name ~bot in
    let conversation = slack_conversation ~owner said in
    (* Either read may yield. A replacement app cannot vouch for any
       part of the audience the previous installation reported. *)
    if Slack_apps.installation_is_current ~keeper_name bot
    then Ok conversation
    else Error "the Slack installation changed during the lookup"
  in
  match answer with
  | Ok conversation -> told (Slack conversation)
  | Error why ->
    Log.Keeper.warn
      ~keeper_name
      "a judge is not told who reads the Slack conversation %s: %s"
      channel_id
      why;
    None
;;

let slack =
  slack_using
    ~environment:Runtime_account_access.keeper_access_environment
    ~read:(fun ~token ~channel_id ->
      Slack_rest_client.conversation_audience
        ?clock:(Eio_context.get_clock_opt ()) ~token ~channel_id ())
;;

module For_testing = struct
  let slack = slack_using
end

let discord ~base_path ~channel_id () =
  (* The host may have seen names only of the channel that a thread hangs from. *)
  let parent = Channel_gate_discord_state.parent_channel_of_thread ~channel_id in
  let or_of_parent find =
    match find channel_id with
    | Some _ as found -> found
    | None -> Option.bind parent find
  in
  let name_of scope id =
    Keeper_connector_names.recall
      ~base_dir:base_path
      ~connector:Keeper_surface_post.discord_label
      ~scope
      ~id
  in
  let guild = or_of_parent (fun channel_id -> Channel_gate_discord_state.guild_of_channel ~channel_id) in
  told
    (Discord
       { server = Option.bind guild (name_of Keeper_connector_names.Server)
       ; name = or_of_parent (name_of Keeper_connector_names.Channel)
       })
;;

let document ~base_path ~keeper_name published () =
  let open_link =
    match published with
    (* Its link opens for nobody else until a person shares it. *)
    | None -> Some false
    | Some id ->
      (match
         Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
           Published_artifact_store.is_shared ~base_path ~id)
       with
       | Ok shared -> Some shared
       | Error error ->
         Log.Keeper.warn
           ~keeper_name
           "a judge is not told whether the link of document %s is open: %s"
           id
           (Published_artifact_store.error_message error);
         None)
  in
  told (Document { open_link })
;;

let post ~base_path ~keeper_name : Keeper_surface_post.delivery_target -> look = function
  | Delivered_to_dashboard -> masc
  | Delivered_to_slack { channel_id; thread_ts = (_ : string option) } ->
    slack ~keeper_name ~channel_id
  | Delivered_to_discord { channel_id } -> discord ~base_path ~channel_id
  | Delivered_to_native (_ : Keeper_native_origin_reply.t) -> nowhere
;;

let question ~base_path ~keeper_name (route : Keeper_continuation_channel.t) : look =
  match route with
  | Slack { channel_id; _ } -> slack ~keeper_name ~channel_id
  | Discord { channel_id; _ } -> discord ~base_path ~channel_id
  | Dashboard _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ -> masc
;;
