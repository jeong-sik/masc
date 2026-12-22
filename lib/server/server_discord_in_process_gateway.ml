(* See .mli for high-level shape. *)

module Gw = Discord_gateway_client
module State = Channel_gate_discord_state
module Model_menu = Server_discord_model_menu

(* Intents requested at IDENTIFY time. *)
let default_intents : Gw.intent list =
  [ Gw.Guilds
  ; Gw.Guild_messages
  ; Gw.Message_content
  ; Gw.Guild_message_reactions
  ; Gw.Direct_messages
  ; Gw.Direct_message_reactions
  ]

(* ---------------------------------------------------------------- *)
(* Env-driven config                                                *)
(* ---------------------------------------------------------------- *)

let bot_token_opt () = Env_config_discord.bot_token_opt ()

(* Trigger policy when none is configured (empty/unset): the value this
   build's config/runtime.toml holds, the same value the settings screen shows
   as the default. A shipped value the grammar rejects is a broken build. *)
let default_trigger_policy () : Gw.trigger_policy =
  let key = String.concat "." [ Runtime_toml_namespace.(key Discord); "trigger_policy" ] in
  match Discord_gateway_state.parse_trigger_policy (Shipped_runtime_toml.string key) with
  | Ok policy -> policy
  | Error detail ->
    raise (Env_config_core.Config_error (Printf.sprintf "this build's %s: %s" key detail))
;;

(* The TOML walk lives in [Connector_trigger_policy]: this module and the
   Slack sibling each carried a byte-for-byte copy of it. A missing file or
   missing key is "unset" (default applies); an unreadable file, malformed
   TOML, wrong field type, or a value the strict grammar rejects is an explicit
   load error and the gateway does not start — never a silent fallback onto a
   policy the operator did not write (masc#25123 / PR #25126 recut).

   Both types are re-exported by type equation rather than aliased, so this
   module still publishes the constructor names its suite reads. *)

module Policy_load = Connector_trigger_policy.Make (struct
  type policy = Gw.trigger_policy

  let table = Runtime_toml_namespace.(key Discord)
  (* [Gw] is the client here, not the state machine: the grammar lives with
     the state module the client re-exports its policy type from. *)
  let parse = Discord_gateway_state.parse_trigger_policy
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
    Printf.sprintf "invalid discord.trigger_policy in %s: %s" path detail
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
  | Ok (Runtime_toml_missing | Trigger_policy_missing) -> Ok (default_trigger_policy ())
;;

let trigger_policy_sync_mu = Cross_context_mutex.create ()
let last_discord_policy_commit_order : Runtime.config_commit_order option ref = ref None
let last_discord_override_clear_order : Runtime.config_commit_order option ref = ref None

let apply_trigger_policy ?commit_order ?clear_override_for_base_path ?actor policy =
  Cross_context_mutex.with_lock trigger_policy_sync_mu (fun () ->
    let apply_in_order latest apply =
      match commit_order, !latest with
      | Some order, Some prev when Runtime.compare_config_commit_order order prev < 0 -> ()
      | _ ->
        Option.iter (fun order -> latest := Some order) commit_order;
        apply ()
    in
    apply_in_order last_discord_policy_commit_order (fun () ->
      Connector_trigger_params.set_discord_configured policy);
    (* A later enable reads the committed default but never clears an
       override. A pending explicit policy edit must still do that once. *)
    Option.iter
      (fun base_path ->
         apply_in_order last_discord_override_clear_order (fun () ->
           Runtime_params.clear ~base_path ?actor Connector_trigger_params.discord))
      clear_override_for_base_path)
;;

(* What the gateway judges by right now: the operator's override when the
   params surface holds one, otherwise what runtime.toml said at boot. Read
   per step by the client, so a change lands on the next message. *)
let current_trigger_policy () =
  Runtime_params.get Connector_trigger_params.discord
;;

(* ---------------------------------------------------------------- *)
(* Inbound delivery                                                 *)
(* ---------------------------------------------------------------- *)

let metadata_opt key = function
  | None -> []
  | Some value ->
      let value = String.trim value in
      if value = "" then [] else [ (key, value) ]

let metadata_bool key value = [ (key, string_of_bool value) ]

(* A full authored message can leave no room for a visible omission
   marker. Keep the admission evidence separate from the author's words. *)
let rich_omission_key = "discord.rich_content_omitted"
let rich_omission omitted = if omitted then metadata_bool rich_omission_key true else []

let discord_conversation ~guild_id ~channel_id ~channel_name ~parent_channel_id =
  let thread_id = Option.map (fun _ -> channel_id) parent_channel_id in
  let conversation : Keeper_external_attention.conversation_ref =
    { conversation_id = Keeper_discord_conversation.id ~guild_id ~channel_id
    ; surface =
        Surface_ref.Discord
          { guild_id; channel_id; channel_name; parent_channel_id; thread_id }
    }
  in
  conversation, thread_id

let discord_delivery ~guild_id ~channel_id ~parent_channel_id ~thread_id ~message_id
    ~author_id ~bot_user_id ~matched_by (original : Keeper_external_attention.item) =
  let ( let* ) = Result.bind in
  let binding =
    match matched_by with
    | Channel_gate_discord_binding.Exact -> Keeper_fork_dialogue.Exact
    | Channel_gate_discord_binding.Parent -> Keeper_fork_dialogue.Parent
    | Channel_gate_discord_binding.Server_binding -> Keeper_fork_dialogue.Server
  in
  let* fork_candidate =
    match original.attachments, guild_id, bot_user_id with
    | Some [], Some workspace, Some receiver ->
      Keeper_fork_dialogue.address
        ~route:(Keeper_fork_dialogue.Discord { parent = parent_channel_id; binding })
        ~workspace ~channel:channel_id ~speaker:author_id ~receiver ~message:message_id
      |> Result.map Option.some
    | Some [], None, _
    | Some [], Some _, None
    | (None | Some (_ :: _)), _, _ -> Ok None
  in
  Result.map
    (fun continuation_channel ->
       let mentions = Keeper_external_attention.authored_mentions original in
       (* A retry can lose attachments or carry a changed set. Only the
          original person's files are eligible for a fresh authorized read. *)
       let attachments =
         Option.value original.attachments ~default:[]
         |> List.filter_map (fun (file : Keeper_external_attention.attachment) -> file.file_id)
         |> Keeper_chat_operation_payload.discord_files
       in
       { Gate_keeper_backend.continuation_channel
       ; fork_candidate
       ; mention_source = Gate_keeper_backend.Recorded_mentions mentions
       ; surface = original.conversation.surface
       ; conversation_id = Some original.conversation.conversation_id
       ; external_message_id = Some message_id
       ; workspace_id = guild_id
       ; attachments
       })
    (Keeper_continuation_channel.discord
       ~guild_id
       ~channel_id
       ~parent_channel_id
       ~thread_id
       ~reply_to_message_id:message_id
       ~user_id:author_id
       ())

(* What a channel is called. [get_channel] answers it once and the name is
   written down; a bot without access to that channel never gets an answer,
   and then the id keeps standing in for the room the way it always did.

   One keeper here is bound to five channels, and before the id was drawn they
   all read as the same [discord] badge. A name reads as a place. *)
let recall_channel_name ~base_dir ~channel_id =
  Keeper_connector_names.recall ~base_dir ~connector:State.channel
    ~scope:Keeper_connector_names.Channel ~id:channel_id

let resolve_channel_name ~base_dir ~channel_id =
  match recall_channel_name ~base_dir ~channel_id with
  | Some _ as known -> known
  | None -> (
    match bot_token_opt () with
    | None -> None
    | Some token -> (
      match Discord_rest_client.snowflake_of_string channel_id with
      | Error _ -> None
      | Ok snowflake -> (
        match
          Discord_rest_client.get_channel
            ?clock:(Eio_context.get_clock_opt ()) ~token ~channel_id:snowflake ()
        with
        (* No access, a rate limit, a deleted channel, no answer within the
           request window. None of those stops the message: the id stands in
           and the next inbound retries. The window needs the clock: without
           one the request waits for the answer as long as it takes, and a
           triggered message waits here on the ordered dispatch worker. *)
        | Error _ -> None
        | Ok json -> (
          match Json_util.get_string json "name" with
          | Some name when String.trim name <> "" ->
            let name = String.trim name in
            Keeper_connector_names.remember ~base_dir ~connector:State.channel
              ~scope:Keeper_connector_names.Channel ~id:channel_id ~name ();
            Some name
          (* A direct message has no name. Absent, not blank. *)
          | Some _ | None -> None))))

let nonblank_string_field json field =
  match Json_util.get_string json field with
  | Some value when String.trim value <> "" -> Some (String.trim value)
  | Some _ | None -> None

let discord_channel_directory_entry json =
  match
    nonblank_string_field json "id",
    nonblank_string_field json "name"
  with
  | Some id, Some name -> Ok (id, name)
  | Some _, None | None, Some _ | None, None ->
    Error "Discord channel response has no id/name pair"

let discord_message_people_entries = function
  | `List messages ->
    let people = Hashtbl.create 32 in
    List.iter
      (fun message ->
         match message with
         | `Assoc fields ->
           (match List.assoc_opt "author" fields with
            | None -> ()
            | Some author ->
              (match nonblank_string_field author "id" with
               | None -> ()
               | Some id when Hashtbl.mem people id -> ()
               | Some id ->
                 let name =
                   match nonblank_string_field author "global_name" with
                   | Some _ as global_name -> global_name
                   | None -> nonblank_string_field author "username"
                 in
                 Option.iter (fun name -> Hashtbl.add people id name) name))
         | _ -> ())
      messages;
    Ok
      (Hashtbl.to_seq people |> List.of_seq
       |> List.sort (fun (left, _) (right, _) -> String.compare left right))
  | _ -> Error "Discord channel messages response is not a list"

let discord_channel_directory_entries = function
  | `List channels ->
    let rec decode acc = function
      | [] -> Ok (List.rev acc)
      | channel :: rest ->
        (match discord_channel_directory_entry channel with
         | Ok entry -> decode (entry :: acc) rest
         | Error _ as error -> error)
    in
    decode [] channels
  | _ -> Error "Discord guild channels response is not a list"

(* The guild object lists its roles, so naming them costs no extra request. *)
let discord_guild_role_entries guild =
  match guild with
  | `Assoc fields ->
    (match List.assoc_opt "roles" fields with
     | Some (`List roles) ->
       discord_channel_directory_entries (`List roles)
       |> Result.map_error (fun _ -> "Discord guild role has no id/name pair")
     | Some _ | None -> Error "Discord guild response has no roles list")
  | _ -> Error "Discord guild response is not an object"

let discord_member_directory_page = function
  | `List members ->
    let entry member =
      match member with
      | `Assoc fields ->
        (match List.assoc_opt "user" fields with
         | None -> Error "Discord guild member has no user"
         | Some user ->
           (match nonblank_string_field user "id" with
            | None -> Error "Discord guild member user has no id"
            | Some id ->
            let name =
             match nonblank_string_field user "global_name" with
             | Some _ as global_name -> global_name
             | None -> nonblank_string_field user "username"
           in
            (match name with
             | Some name -> Ok (id, name)
             | None -> Error "Discord guild member user has no name")))
      | _ -> Error "Discord guild member is not an object"
    in
    let rec decode acc = function
      | [] -> Ok (List.rev acc)
      | member :: rest ->
        (match entry member with
         | Ok value -> decode (value :: acc) rest
         | Error _ as error -> error)
    in
    (match decode [] members with
     | Error _ as error -> error
     | Ok entries ->
       let after = List.rev entries |> List.find_map (fun (id, _) -> Some id) in
       Ok (entries, after, List.length members))
  | _ -> Error "Discord guild members response is not a list"

let remember_directory_entries ~base_dir ~scope entries =
  Keeper_connector_names.remember_many ~base_dir ~connector:State.channel ~scope entries

let discord_recent_message_limit = 100
let discord_member_page_limit = 1000

type directory_rest_failure =
  | Directory_authentication_failed
  | Directory_permission_denied
  | Directory_channel_gone
  | Directory_operation_failed

(* A deleted channel answers 10003 (Unknown Channel) for as long as it is
   gone — no retry ever brings it back. The refresh loop used to re-ask
   every bound dead channel on every pass; these are remembered per process
   and skipped, and a restart re-checks the verdict. *)
let gone_bound_channels : (string, unit) Hashtbl.t = Hashtbl.create 4

let classify_directory_rest_failure = function
  | Discord_rest_client.Http_status { code = 401; _ } ->
    Directory_authentication_failed
  | Discord_rest_client.Discord_api { http_status = 401; _ } ->
    Directory_authentication_failed
  | Discord_rest_client.Discord_api { code = 10003; _ } ->
    Directory_channel_gone
  | Discord_rest_client.Http_status { code = 403; _ }
  | Discord_rest_client.Discord_api { http_status = 403; _ }
  | Discord_rest_client.Discord_api { code = 50001 | 50013; _ } ->
    Directory_permission_denied
  | Discord_rest_client.Request_refused _
  | Discord_rest_client.Delivery_withdrawn
  | Discord_rest_client.Delivery_unverified
  | Discord_rest_client.Network _
  | Discord_rest_client.Http_status _
  | Discord_rest_client.Discord_api _
  | Discord_rest_client.Rate_limited _
  | Discord_rest_client.Other _ -> Directory_operation_failed

let refresh_discord_directory_once ~clock ~base_dir ~token =
  State.record_directory_refresh_started ();
  let servers = Hashtbl.create 8 in
  let channels = Hashtbl.create 64 in
  let people = Hashtbl.create 256 in
  let authentication_failed = ref [] in
  let permission_denied = ref [] in
  let errors = ref [] in
  let remember ~scope table entries =
    List.iter (fun (id, name) -> Hashtbl.replace table id name) entries;
    remember_directory_entries ~base_dir ~scope entries
  in
  let record_rest_error ~scope ~target error =
    let detail = Format.asprintf "%a" Discord_rest_client.pp_error error in
    let classification = classify_directory_rest_failure error in
    (match classification with
     | Directory_authentication_failed ->
       authentication_failed := scope :: !authentication_failed
     | Directory_permission_denied ->
       permission_denied := scope :: !permission_denied
     | Directory_channel_gone -> ()
     | Directory_operation_failed -> errors := scope :: !errors);
    let reason = match classification with
      | Directory_authentication_failed ->
        "the bot token was rejected — check the token"
      | Directory_permission_denied ->
        "the bot lacks access (channel/server permissions) — grant access or \
         unbind it"
      | Directory_channel_gone ->
        "the channel is deleted"
      | Directory_operation_failed -> ""
    in
    Log.Server.warn "Discord directory %s target=%s: %s%s%s" scope target detail
      (if reason = "" then "" else " — ") reason
  in
  let refresh_channel channel_id =
    if Hashtbl.mem gone_bound_channels channel_id then ()
    else
    match Discord_rest_client.snowflake_of_string channel_id with
    | Error detail ->
      Log.Server.warn "Discord directory skipped channel %s: %s" channel_id detail
    | Ok channel_snowflake ->
      (match
         Discord_rest_client.get_channel ~clock ~token
           ~channel_id:channel_snowflake ()
       with
       | Error error ->
         (match classify_directory_rest_failure error with
          | Directory_channel_gone ->
            Hashtbl.replace gone_bound_channels channel_id ();
            Log.Server.warn
              "Discord directory bound channel %s is deleted (10003); skipping                it until restart — unbind it to stop this warning"
              channel_id
          | Directory_authentication_failed | Directory_permission_denied
          | Directory_operation_failed -> record_rest_error ~scope:"bound_channel" ~target:channel_id error)
       | Ok json ->
         (match discord_channel_directory_entry json with
          | Error detail ->
            Log.Server.warn "Discord channel directory rejected channel=%s: %s"
              channel_id detail
          | Ok (returned_id, name) when String.equal returned_id channel_id ->
            remember ~scope:Keeper_connector_names.Channel channels
              [ returned_id, name ]
          | Ok (returned_id, _) ->
            Log.Server.warn
              "Discord channel directory identity mismatch requested=%s returned=%s"
              channel_id returned_id));
      (match
         Discord_rest_client.get_channel_messages ~clock ~token
           ~channel_id:channel_snowflake ~limit:discord_recent_message_limit ()
       with
       | Error error ->
         record_rest_error ~scope:"recent_people" ~target:channel_id error
       | Ok json ->
         (match discord_message_people_entries json with
          | Error detail ->
            Log.Server.warn "Discord people directory rejected channel=%s: %s"
              channel_id detail
          | Ok entries ->
            remember ~scope:Keeper_connector_names.Person people entries))
  in
  let refresh_guild guild_id =
    match Discord_rest_client.snowflake_of_string guild_id with
    | Error detail ->
      errors := "server_identity" :: !errors;
      Log.Server.warn "Discord directory invalid guild id %s: %s" guild_id detail
    | Ok guild_snowflake ->
      (match Discord_rest_client.get_guild ~clock ~token ~guild_id:guild_snowflake () with
       | Error error -> record_rest_error ~scope:"server" ~target:guild_id error
       | Ok json ->
         (match discord_channel_directory_entry json with
          | Ok (returned_id, name) when String.equal returned_id guild_id ->
            remember ~scope:Keeper_connector_names.Server servers [ returned_id, name ]
          | Ok (returned_id, _) ->
            errors := "server: identity mismatch" :: !errors;
            Log.Server.warn
              "Discord directory server identity mismatch requested=%s returned=%s"
              guild_id returned_id
          | Error detail ->
            errors := "server" :: !errors;
            Log.Server.warn "Discord directory server rejected guild=%s: %s"
              guild_id detail);
         (match discord_guild_role_entries json with
          | Ok entries ->
            remember_directory_entries ~base_dir ~scope:Keeper_connector_names.Role entries
          | Error detail ->
            errors := "roles" :: !errors;
            Log.Server.warn "Discord directory roles rejected guild=%s: %s"
              guild_id detail));
      (match
         Discord_rest_client.get_guild_channels ~clock ~token
           ~guild_id:guild_snowflake ()
       with
       | Error error -> record_rest_error ~scope:"channels" ~target:guild_id error
       | Ok json ->
         (match discord_channel_directory_entries json with
          | Ok entries ->
            remember ~scope:Keeper_connector_names.Channel channels entries;
            (* One append per guild: the relations the file lacks go in as one
               write, and a file that refuses them refuses the guild once. *)
            (match
               State.register_guild_channels ~guild_id
                 ~channel_ids:(List.map fst entries)
             with
             | Ok () -> ()
             | Error error ->
               errors := "channel_guilds" :: !errors;
               Log.Server.warn
                 "Discord directory could not keep channel guild rows guild=%s: %s"
                 guild_id
                 (Channel_gate_discord_guild_registry.error_to_string error))
          | Error detail ->
            errors := "channels" :: !errors;
            Log.Server.warn "Discord directory channels rejected guild=%s: %s"
              guild_id detail));
      let seen_member_cursors = Hashtbl.create 16 in
      let rec refresh_members after =
        match
          Discord_rest_client.get_guild_members ~clock ~token
            ~guild_id:guild_snowflake ~limit:discord_member_page_limit ?after ()
        with
        | Error error -> record_rest_error ~scope:"members" ~target:guild_id error
        | Ok json ->
          (match discord_member_directory_page json with
           | Error detail ->
             errors := "members" :: !errors;
             Log.Server.warn "Discord directory members rejected guild=%s: %s"
               guild_id detail
           | Ok (entries, next_after, count) ->
             remember ~scope:Keeper_connector_names.Person people entries;
             if count = discord_member_page_limit then
               match next_after with
               | None ->
                 errors :=
                   "members: full page has no cursor"
                   :: !errors
               | Some cursor ->
                 if Hashtbl.mem seen_member_cursors cursor then begin
                   errors := "members: cursor did not advance" :: !errors;
                   Log.Server.warn
                     "Discord directory member cursor repeated guild=%s cursor=%s"
                     guild_id cursor
                 end else begin
                   Hashtbl.replace seen_member_cursors cursor ();
                   match Discord_rest_client.snowflake_of_string cursor with
                   | Ok cursor -> refresh_members (Some cursor)
                   | Error detail ->
                     errors := "members_cursor" :: !errors;
                     Log.Server.warn
                       "Discord directory member cursor rejected guild=%s: %s"
                       guild_id detail
                 end)
      in
      refresh_members None
  in
  List.iter refresh_guild (State.current_guild_ids ());
  (match State.configured_channel_ids_result () with
   | Error error ->
     errors := "bindings" :: !errors;
     Log.Server.warn "Discord directory binding read failed: %s"
       (State.binding_lookup_error_to_string error)
   | Ok channel_ids -> List.iter refresh_channel channel_ids);
  State.record_directory_refresh_finished
    ~server_count:(Hashtbl.length servers)
    ~channel_count:(Hashtbl.length channels)
    ~person_count:(Hashtbl.length people)
    ~authentication_failed:!authentication_failed
    ~permission_denied:!permission_denied ~errors:!errors

(* READY and successful binds share one coalescing queue. A request arriving
   during network I/O sets [pending]; the worker rereads the authoritative
   binding store before the follow-up pass, so a just-created binding is not
   stranded until the next reconnect. The global mutex protects only booleans
   and is never held across I/O or a fiber yield. *)
let discord_directory_refresh_mu = Stdlib.Mutex.create ()
let discord_directory_refresh_running = ref false
let discord_directory_refresh_pending = ref false

let with_directory_refresh_lock f =
  Stdlib.Mutex.lock discord_directory_refresh_mu;
  match f () with
  | result ->
    Stdlib.Mutex.unlock discord_directory_refresh_mu;
    result
  | exception exn ->
    Stdlib.Mutex.unlock discord_directory_refresh_mu;
    raise exn

let request_directory_refresh ~sw ~clock ~base_dir =
  match bot_token_opt () with
  | None -> ()
  | Some token ->
    if Option.is_some (Eio.Switch.get_error sw) then ()
    else (
      let start_worker =
        with_directory_refresh_lock (fun () ->
          discord_directory_refresh_pending := true;
          if !discord_directory_refresh_running then false
          else begin
            discord_directory_refresh_running := true;
            true
          end)
      in
      if start_worker then (
        let started = Atomic.make false in
        let stop_worker () =
          with_directory_refresh_lock (fun () ->
            discord_directory_refresh_running := false;
            discord_directory_refresh_pending := false)
        in
        try
          Eio.Fiber.fork ~sw (fun () ->
            Atomic.set started true;
            let take_pending_or_stop () =
              with_directory_refresh_lock (fun () ->
                if !discord_directory_refresh_pending then begin
                  discord_directory_refresh_pending := false;
                  true
                end else begin
                  discord_directory_refresh_running := false;
                  false
                end)
            in
            let rec loop () =
              if take_pending_or_stop () then begin
                refresh_discord_directory_once ~clock ~base_dir ~token;
                loop ()
              end
            in
            try loop () with
            | Eio.Cancel.Cancelled _ as exn ->
              stop_worker ();
              raise exn
            | exn ->
              stop_worker ();
              State.record_directory_refresh_finished ~server_count:0
                ~channel_count:0 ~person_count:0 ~authentication_failed:[]
                ~permission_denied:[]
                ~errors:[ "worker" ];
              Log.Server.error "Discord directory refresh crashed: %s"
                (Printexc.to_string exn));
          if not (Atomic.get started) && Option.is_some (Eio.Switch.get_error sw)
          then stop_worker ()
        with
        | exn ->
          stop_worker ();
          raise exn))

(* One Discord message in one conversation has one identity: the attention
   row's dedupe key and the event id derived from it. *)
let discord_attention_dedupe_key
      ~(conversation : Keeper_external_attention.conversation_ref) ~message_id =
  Keeper_external_attention.discord_message_dedupe_key
    ~conversation_id:conversation.conversation_id ~message_id

let discord_attention_event_id ~conversation ~message_id =
  Keeper_external_attention.event_id_of_dedupe_key
    (discord_attention_dedupe_key ~conversation ~message_id)

type admission_route =
  | Triggered_route of { explicit_mentions_bot : bool }
  | Model_confirmation_route of { explicit_mentions_bot : bool }
  | Wake_route
  | Passive_route

(* Older rows labelled both ordinary questions and confirmations
   "triggered". Keep their history, but never reinterpret them as a new
   dispatch without the original model choice. *)
let route_label = function
  | Triggered_route _ -> "ordinary"
  | Model_confirmation_route _ -> "model_confirmation"
  | Wake_route -> "ambient"
  | Passive_route -> "passive"

(* A changed policy cannot turn an existing receipt into another producer.
   Channel names and nicknames can change. Only the stored names are replayed. *)
let restore_original ~keeper_name ~(conversation : Keeper_external_attention.conversation_ref)
      ~guild_id ~channel_id ~message_id
      ~author_id ~route (original : Keeper_external_attention.item) =
  let metadata key =
    List.filter_map (fun (k, v) -> if String.equal k key then Some v else None)
      original.metadata
  in
  match original.conversation.surface, conversation.surface,
        original.external_message with
  | Surface_ref.Discord surface, Discord incoming, Some message
    when String.equal original.keeper_name keeper_name
      && String.equal original.source_label State.channel
      && String.equal original.dedupe_key (discord_attention_dedupe_key ~conversation ~message_id)
      && String.equal original.event_id (discord_attention_event_id ~conversation ~message_id)
      && String.equal original.conversation.conversation_id conversation.conversation_id
      && original.actor.authority = Keeper_chat_store.External
      && original.actor.actor_id = Some author_id
      && surface.guild_id = guild_id && String.equal surface.channel_id channel_id
      && surface.parent_channel_id = incoming.parent_channel_id
      && surface.thread_id = incoming.thread_id
      && Surface_ref.equal message.surface original.conversation.surface
      && String.equal message.message_id message_id
      && metadata "route" = [ route_label route ] ->
    (match metadata "mentions_bot" with
     | [ "true" ] -> Ok (original, true)
     | [ "false" ] -> Ok (original, false)
     | [] | _ :: _ -> Error "Discord attention has no unique mention fact")
  | (Discord _ | Slack _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _),
    (Discord _ | Slack _ | Dashboard _ | Webhook _ | Agent | Broadcast | Gate _), _ ->
    Error "Discord attention does not identify this source, Keeper and admission route"
;;

(* The append window cannot prove that a message is new. Look up the first
   recorded item even if a large intervening message pushed it out of the tail.
   A damaged or incomplete log cannot authorize a new admission. *)
let check_message_coordinates ~keeper_name ~message_id ~author_id ~channel_id ~guild_id =
  let open Result.Syntax in
  let* _ = Keeper_id.Keeper_name.of_string keeper_name in
  let rec check_ids = function
    | [] -> Ok ()
    | id :: rest ->
      let* _ = Keeper_chat_delivery_identity.Request_id.of_string id in
      check_ids rest
  in
  check_ids (message_id :: author_id :: channel_id :: Option.to_list guild_id)
;;

type original_error = Keeper_discord_passive_inbox.admission_error =
  | Unavailable of string
  | Incompatible of string

let original_error_detail = function Unavailable detail | Incompatible detail -> detail

let original_attention ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
      ~message_id ~author_id ~route =
  let open Result.Syntax in
  let incompatible detail = Incompatible detail in
  let* () = check_message_coordinates ~keeper_name ~message_id ~author_id ~channel_id ~guild_id
      |> Result.map_error incompatible in
  let event_id = discord_attention_event_id ~conversation ~message_id in
  let* original = Keeper_external_attention.confirm_original
      ~base_path:base_dir ~keeper_name ~event_id
      |> Result.map_error (fun detail -> Unavailable detail) in
  match original with
  | None -> Ok None
  | Some original ->
    restore_original ~keeper_name ~conversation ~guild_id ~channel_id ~message_id
      ~author_id ~route original |> Result.map_error incompatible |> Result.map Option.some
;;

let check_author ~author_id ~author_is_user_message ((original, _) as admission) =
  let user = author_is_user_message && Connector_account_ref.is_discord_snowflake author_id in
  if Bool.equal user (Option.is_some (Keeper_external_attention.original_message_account original))
  then Ok admission
  else Error "Discord message author classification changed during redelivery"
;;

(* The timeline keeps file metadata without the signed URL. An unknown
   byte count stays [None] from gateway decoding through persistence. *)
let attention_attachments ~redact ~author_is_user_message attachments =
  List.map
    (fun (attachment : Discord_gateway_state.inbound_attachment) ->
       let file =
         Keeper_external_attention.attachment ~name:(Some (redact attachment.ia_filename))
           ~media_type:(Option.map redact attachment.ia_content_type)
           ~bytes:attachment.ia_size
       in
       if author_is_user_message && Connector_account_ref.is_discord_snowflake attachment.ia_id
       then Keeper_external_attention.with_file_id attachment.ia_id file
       else file)
    attachments

module Deferred = Keeper_discord_passive_inbox.Deferred

let admission_binding (resolution : State.keeper_binding_resolution) =
  { Channel_gate_discord_binding.target = resolution.bound
  ; keeper_name = resolution.keeper_name; stance = resolution.stance }
;;

let observe_attention ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
      ~message_id ~author_id ~author_name ~route (data : Deferred.candidate) =
  let open Result.Syntax in
  let incompatible detail = Incompatible detail in
  let item = data.item and text = data.activity_text and authored_text = data.authored_text in
  let* observed = Keeper_external_attention.record_original
      ~activity_text:text ?authored_text ~base_path:base_dir item
      |> Result.map_error (fun detail -> Unavailable detail) in
  let* stored =
    match observed with
    | `Recorded original ->
      Option.iter
        (fun name ->
          Keeper_connector_names.remember ~base_dir ~connector:State.channel
            ~scope:Keeper_connector_names.Person ~id:author_id ~name ())
        author_name;
      Ok original
    | `Duplicate original ->
      match route with
      | Model_confirmation_route _ -> Error (Incompatible "Discord confirmation already admitted")
      | Triggered_route _ | Wake_route | Passive_route -> Ok original
  in
  restore_original ~keeper_name ~conversation ~guild_id ~channel_id ~message_id
    ~author_id ~route stored
  |> Result.map_error incompatible
;;

(* An unreadable log proves neither that an event is new nor that the
   incoming edit is its original. Keep only the first candidate, outside
   the set of admissions that can be projected into the transcript. *)
let admit_observation ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
      ~message_id ~author_id ~author_name ~route (data : Deferred.candidate) =
  let open Result.Syntax in
  let unavailable detail = Unavailable detail and incompatible detail = Incompatible detail in
  let* () = check_message_coordinates ~keeper_name ~message_id ~author_id ~channel_id ~guild_id
      |> Result.map_error incompatible in
  let base_path = base_dir in
  let* pending = Deferred.pending ~base_path ~keeper_name ~event_id:data.item.event_id ()
      |> Result.map_error unavailable in
  let* selected =
    match pending with
    | [] -> Ok data
    | [held] ->
      let first = Deferred.candidate held in
      let* same = Deferred.current ~base_path held |> Result.map_error unavailable in
      let* _ = restore_original ~keeper_name ~conversation ~guild_id ~channel_id ~message_id
          ~author_id ~route first.item |> Result.map_error incompatible in
      if same && first.binding = data.binding && first.user_message = data.user_message then
        Ok (Deferred.mask ~base_path first)
      else Error (Incompatible "Discord candidate changed Keeper, binding or author")
    | _ :: _ :: _ -> Error (Incompatible "multiple deferred Discord admissions")
  in
  let save () = Deferred.hold ~base_path ~message_id selected |> Result.map_error unavailable in
  (* A wake has two durable sinks after the log. A process exit between
     committing its chat slot and enqueuing the stimulus must be repairable. *)
  let* () = match route, pending with
    | Wake_route, [] -> save ()
    | (Triggered_route _ | Model_confirmation_route _ | Wake_route | Passive_route), _ -> Ok ()
  in
  let observed =
    let* admission = observe_attention ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
        ~message_id ~author_id ~author_name ~route selected in
    check_author ~author_id ~author_is_user_message:data.user_message admission
    |> Result.map_error incompatible
  in
  match observed, route, pending with
  | Error (Unavailable _), Passive_route, [] ->
    let* () = save () in
    observed
  | Error (Incompatible _), Wake_route, [] ->
    (* The log already proved another producer or actor. Release the wake
       reservation made by this call under the admission lock. *)
    let* entries = Deferred.pending ~base_path ~keeper_name ~event_id:data.item.event_id ()
        |> Result.map_error unavailable in
    let* () = match entries with
      | [held] -> Deferred.retire ~base_path held |> Result.map_error unavailable
      | [] | _ :: _ :: _ -> Ok ()
    in
    observed
  | (Ok _ | Error (Unavailable _ | Incompatible _)),
    (Triggered_route _ | Model_confirmation_route _ | Passive_route | Wake_route), _ -> observed
;;

(* [content] is what the Keeper reads, with a line per file; [text] is the
   message before those lines, which the timeline shows beside the files. *)
let record_external_attention ~resolution ~base_dir ~keeper_name ~guild_id ~channel_id
      ~(conversation : Keeper_external_attention.conversation_ref)
      ~message_id ~author_id ~author_name ~display_name ~content ~text ~rich_omitted ~authored_text ~attachments
      ~mentions_bot ~author_is_user_message ~route ~urgency
  =
  let dedupe_key = discord_attention_dedupe_key ~conversation ~message_id in
  let event_id = discord_attention_event_id ~conversation ~message_id in
  let item : Keeper_external_attention.item =
    { event_id
    ; dedupe_key
    ; keeper_name
    ; conversation
    ; external_message =
        Some { surface = conversation.surface; message_id; reply_to_message_id = None }
    ; source_label = State.channel
    ; actor =
        { actor_id = Some author_id
        ; display_name
        ; authority = Keeper_chat_store.External
        ; account =
            (if author_is_user_message then
               Connector_account_ref.discord_user author_id
               |> Option.map (fun account -> Keeper_external_attention.Account_of_original_message account)
             else None)
        }
    ; urgency
    ; content_preview = content
    ; content_ref = None
    ; received_at =
        Unix.gettimeofday ()
        (* NDT-OK: Discord ingress wall-clock timestamp. The value is
           persisted as event evidence and for pending-order projection;
           it does not branch deterministic policy. *)
    ; metadata =
        [ "route", route_label route
        ; "mentions_bot", string_of_bool mentions_bot
        ; "discord_channel_id", channel_id
        ]
        @ metadata_opt "discord_guild_id" guild_id
        @ rich_omission rich_omitted
        @ (match route with
           | Triggered_route { explicit_mentions_bot } | Model_confirmation_route { explicit_mentions_bot } ->
             metadata_bool "discord.explicit_mentions_bot" explicit_mentions_bot
           | Wake_route | Passive_route -> [])
    ; attachments = Some attachments
    }
  in
  let data : Deferred.candidate =
    { item; activity_text = text; authored_text; binding = admission_binding resolution
    ; user_message = author_is_user_message } in
  admit_observation ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
    ~message_id ~author_id ~author_name ~route data
;;

(* The relation is known to this process even when the cache file refuses it,
   so ingress goes on. The refusal is logged each time the channel is named
   until the file takes the relation, which is how long the operator has to fix
   the file. *)
let remember_channel_guild ~channel_id guild_id =
  Option.iter
    (fun guild_id ->
       match State.register_channel_guild ~channel_id ~guild_id with
       | Ok () -> ()
       | Error error ->
         Log.Server.warn
           "Discord channel guild row not kept channel=%s guild=%s: %s"
           channel_id
           guild_id
           (Channel_gate_discord_guild_registry.error_to_string error))
    guild_id

let log_binding_lookup_failure ~channel_id error =
  let detail =
    Format.asprintf "%a" State.pp_binding_lookup_error error
  in
  Log.Server.error
    "Discord binding lookup failed (channel=%s): %s"
    channel_id
    detail

(* The state machine already judged the connector policy and
   [passed_connector_policy] says which way. A row that sets its own policy
   replaces that verdict, and a bound direct message without one starts a
   turn on each message a person wrote. *)
let message_starts_turn ~(resolution : State.keeper_binding_resolution)
      ~passed_connector_policy ~channel_id ~guild_id ~author_id ~author_is_bot
      ~author_is_user_message ~explicit_mentions_bot ~replies_to_bot_with_ping =
  match resolution.stance.Channel_gate_discord_binding.trigger, guild_id with
  | Some policy, _ ->
    Discord_gateway_state.message_starts_turn
      policy
      ~author_id
      ~author_is_bot
      ~explicit_mentions_bot
      ~replies_to_bot_with_ping
      ~is_thread:(State.is_known_thread ~channel_id)
  | None, None -> author_is_user_message
  | None, Some _ -> passed_connector_policy
;;

(* Mention rendering waits for the channel binding (#51900): one Discord
   application serves every bound channel, so the bot's own mention means the
   Keeper this channel is bound to and is written as that Keeper's name, as on
   Slack (#28401). Decoding already judged [mentions_bot] on the wire text with
   the same [bot_user_id]. *)
let render_for_keeper ~base_dir ~bot_user_id ~keeper_name ~resolved_mentions raw_content =
  let recall scope id =
    Keeper_connector_names.recall ~base_dir ~connector:State.channel ~scope ~id
  in
  let resolved_mentions =
    Discord_gateway_state.name_place_mentions
      ~channel_name:(recall Keeper_connector_names.Channel)
      ~role_name:(recall Keeper_connector_names.Role)
      resolved_mentions
  in
  let self : Connector_self_mention.t =
    match bot_user_id with
    | None -> Connector_self_mention.Bot_user_id_unknown
    | Some bot_user_id ->
      Connector_self_mention.Bound_keeper { bot_user_id; keeper_name }
  in
  Discord_gateway_state.render_content ~self ~resolved_mentions raw_content

let message_author_name ~author_name = function
  | Some _ as nickname -> nickname
  | None -> author_name

(* The mark a message gets when its Keeper's queue takes it. *)
let receipt_emoji = Discord_rest_client.reaction_emoji_of_string "👀"

let react_with_receipt ~authorize ~channel_id ~message_id =
  let ( let* ) = Result.bind in
  let* channel_id = Discord_rest_client.snowflake_of_string channel_id in
  let* message_id = Discord_rest_client.snowflake_of_string message_id in
  let* emoji = receipt_emoji in
  State.add_reaction ~authorize:(fun () -> Discord_rest_client.permission (authorize ())) ?clock:(Eio_context.get_clock_opt ()) ~channel_id ~message_id
    ~emoji ()
  |> Result.map_error (Format.asprintf "%a" State.pp_send_error)
;;

type model_routing =
  { menu : Model_menu.t
  ; select : model_choice:Keeper_chat_operation_payload.discord_selection ->
      delivery:Gate_keeper_backend.connector_delivery -> Channel_gate.dispatch_fn
  ; post : authorize:(unit -> bool) -> channel_id:string -> reply_to_message_id:string -> content:string ->
      (string, State.send_error) result
  }

type reply_purpose =
  | Ordinary_turn
  | Unconfirmed_question
    (* This delivery cannot start a turn. The log cannot tell us whether
       an earlier delivery of the same question already started one. *)
  | Model_control of (string -> unit)

type model_control = Plain | Claimed | Reserved of model_routing

let post_reply ~authorize ~channel_id ~reply_to_message_id ~content =
  State.send_message ~authorize:(fun () -> Discord_rest_client.permission (authorize ())) ?clock:(Eio_context.get_clock_opt ()) ~channel_id
    ~content ~reply_to_message_id ()
;;

(* Files, said as references rather than carried as bytes.

   Discord gives a url, a name and a size; the bytes live behind that url and
   fetching them is a separate decision with its own size cap, trust question
   and failure mode. Writing them into the store's [data] field empty would
   make "not fetched" and "empty file" the same row, so the reference is what
   travels and it says so.

   Appended to the message the Keeper reads because Discord's own clients show
   a file as part of the message: a caption with a photo under it is one thing
   said, and splitting them here would hide half of it. *)
let accept_message_create
      ~(resolution : State.keeper_binding_resolution)
      ~active_message ~dispatch_for_delivery ~control ~current_installation ~post ~react
      ~(channel_id : string) ~(message_id : string)
      ~(guild_id : string option)
      ~base_dir
      ~(author_id : string) ~(author_name : string option)
      ~guild_nickname
      ~rich_content
      ~(raw_content : string)
      ~(resolved_mentions : Discord_gateway_state.resolved_mention list)
      ~(bot_user_id : string option)
      ~(attachments : Discord_gateway_state.inbound_attachment list)
      ~(mentions_bot : bool)
      ~(explicit_mentions_bot : bool)
      ~author_is_user_message
      ~(message_reference_channel_id : string option)
      ~(message_reference_message_id : string option)
      ~(referenced_message_author_id : string option) () =
    let keeper_name = resolution.State.keeper_name in
    (* The ingress lane survives both gateway restarts and Keeper removal.
       Each send attempt still needs the original owner, route and bot. *)
    let authorize () =
      Keeper_discord_passive_inbox.active_current active_message
      && current_installation ()
    in
    let post = post ~authorize in
    let render = render_for_keeper ~base_dir ~bot_user_id ~keeper_name ~resolved_mentions in
    let authored_content = render raw_content in
    let Discord_gateway_state.{ text; content; rich_omitted } =
      Discord_gateway_state.inbound_body ~max_bytes:(Channel_gate.max_content_length ())
        ~authored_content ~rich_content ~attachments
    in
    let channel_name = resolve_channel_name ~base_dir ~channel_id in
    let parent_channel_id = resolution.parent_channel_id in
    let conversation, thread_id =
      discord_conversation ~guild_id ~channel_id ~channel_name ~parent_channel_id
    in
    let display_name = message_author_name ~author_name guild_nickname in
    let metadata =
      [ ("conversation_id", conversation.conversation_id)
      ; ("external_message_id", message_id)
      ; ("discord.channel_id", channel_id)
      ; ("discord.message_id", message_id)
      ; ( "discord.binding_matched_by"
        , Channel_gate_discord_binding.matched_by_to_string resolution.matched_by )
      ]
      @ metadata_opt "discord.bound_channel_id"
          (match resolution.bound with
           | Channel_gate_discord_binding.Channel id -> Some id
           | Channel_gate_discord_binding.Server _ -> None)
      @ metadata_opt "discord.bound_server_id"
          (match resolution.bound with
           | Channel_gate_discord_binding.Server id -> Some id
           | Channel_gate_discord_binding.Channel _ -> None)
      @ metadata_opt "discord.guild_id" guild_id
      @ metadata_opt "discord.message_reference_channel_id"
          message_reference_channel_id
      @ metadata_opt "discord.message_reference_message_id"
          message_reference_message_id
      @ metadata_opt "discord.referenced_message_author_id"
          referenced_message_author_id
    in
    let urgency =
      if mentions_bot then Keeper_external_attention.Mention
      else
        match guild_id with
        | None -> Keeper_external_attention.Direct_message
        | Some _ -> Keeper_external_attention.Ambient
    in
    let msg : Channel_gate.inbound_message =
      { channel = State.channel
      ; channel_user_id = author_id
      ; channel_user_name = Option.value display_name ~default:author_id
        (* NDT-OK: display name; the
           snowflake stands in only for malformed payloads missing both —
           the gate contract requires a non-empty name. *)
      ; channel_workspace_id = Option.value guild_id ~default:""
        (* sound-partial: allow — [guild_id]=None is a DM (a known state,
           not a parse failure), so the "" default at the stringly gate
           layer is total, not permissive; the typed
           [delivery.workspace_id] carries the explicit absence ([None]). *)
      ; keeper_name
      ; content
      ; idempotency_key = Keeper_fork_dialogue.discord_operation ~message:message_id
      ; metadata
      }
    in
    let triggered = Triggered_route { explicit_mentions_bot } in
    (* The gate can immediately read passive history. Return the dispatch
       from the admission lock and run it once that lock is released. *)
    let decided outcome = Some (fun () -> outcome) in
    let dispatch_original purpose ~dispatch admission =
      let deliver () =
        let open Result.Syntax in
        let* original, mentioned = check_author ~author_id ~author_is_user_message admission in
        let* delivery =
          discord_delivery ~guild_id ~channel_id ~parent_channel_id ~thread_id ~message_id
            ~author_id ~bot_user_id ~matched_by:resolution.State.matched_by original
        in
        (* The structured bot ping is independent of mentions in the text.
           Both facts must come from the same recorded admission. *)
        let metadata = metadata
          @ metadata_opt rich_omission_key (List.assoc_opt rich_omission_key original.metadata)
          @ metadata_bool "discord.mentions_bot" mentioned
          @ metadata_bool "mentions_bound_keeper" mentioned
          @ metadata_opt "discord.explicit_mentions_bot"
              (List.assoc_opt "discord.explicit_mentions_bot" original.metadata)
        in
        let channel_user_name = Option.value original.actor.display_name ~default:author_id in
        let msg = { msg with content = original.content_preview; channel_user_name; metadata } in
        Ok (delivery, msg)
      in
      match deliver () with
      | Error detail -> decided (Error (Channel_gate.Internal detail), Ordinary_turn)
      | Ok (delivery, msg) ->
        Some (fun () -> Channel_gate.handle_inbound ~dispatch:(dispatch delivery) msg, purpose)
    in
    (* Menu drafts and controls must never become Keeper input or attention.
       A confirmed question has its own route and cannot replay as an
       ordinary turn or take a second model choice. *)
    let submit purpose ~route ~dispatch ~content ~text ~rich_omitted ~authored_text =
      let attachments = attention_attachments ~redact:Fun.id ~author_is_user_message attachments in
      match record_external_attention ~resolution ~base_dir ~keeper_name ~guild_id ~channel_id ~conversation
              ~message_id ~author_id ~author_name ~display_name ~content ~text ~rich_omitted
              ~authored_text:(Some authored_text) ~attachments ~mentions_bot ~author_is_user_message
              ~route ~urgency with
      | Error error ->
        let purpose =
          match purpose, error with
          | Ordinary_turn, Unavailable _ when author_is_user_message -> Unconfirmed_question
          | (Ordinary_turn | Unconfirmed_question | Model_control _),
            (Unavailable _ | Incompatible _) -> purpose
        in
        decided (Error (Channel_gate.Internal (original_error_detail error)), purpose)
      | Ok admission -> dispatch_original purpose ~dispatch admission
    in
    let ordinary () =
      submit Ordinary_turn ~route:triggered ~dispatch:dispatch_for_delivery
        ~content ~text ~rich_omitted ~authored_text:authored_content
    in
    let local content posted =
      decided (Ok { Channel_gate.keeper_name; content; structured = None;
                    turn_stats = None; message_request = None }, Model_control posted)
    in
    let validation = Channel_gate.validate msg in
    let reject error =
      match control with
      | Claimed -> None
      | Reserved { menu; _ } when author_is_user_message && Option.is_some bot_user_id ->
        if Model_menu.first_delivery menu ~message_id then
          decided (Error error, Model_control (Model_menu.notice_posted menu))
        else None
      | Plain | Reserved _ -> decided (Error error, Ordinary_turn)
    in
    let decide (permission : Keeper_discord_passive_inbox.active_admission) =
      (* A retry that now pings the bot or looks like a menu must not
         replace a held passive message. A repaired log can still prove
         that an ordinary question predated that passive candidate. *)
      let previous =
        match permission, control, validation with
        | May_record, Plain, Ok () -> Ok None
        | Confirm_only, _, _ | May_record, (Claimed | Reserved _), _
        | May_record, Plain, Error _ ->
          original_attention ~base_dir ~keeper_name ~conversation ~guild_id ~channel_id
            ~message_id ~author_id ~route:triggered
      in
      match previous with
      | Error (Unavailable detail) when permission = May_record && Result.is_ok validation ->
        reject (Channel_gate.Internal detail)
      | Error (Unavailable detail | Incompatible detail) ->
        decided (Error (Channel_gate.Internal detail), Ordinary_turn)
      | Ok (Some admission) ->
        (* A retry may have lost every file, or now look like a command.
           Validate the admitted question in [handle_inbound] instead. *)
        dispatch_original Ordinary_turn ~dispatch:dispatch_for_delivery admission
      | Ok None when permission = Confirm_only -> None
      | Ok None ->
        match validation, control with
        | Error err, (Plain | Claimed | Reserved _) -> reject (Channel_gate.Validation err)
        | Ok (), Claimed -> None
        | Ok (), Plain -> ordinary ()
        | Ok (), Reserved { menu; select; post = _ } ->
          let origin : Model_menu.origin =
            { guild = guild_id; channel = channel_id; keeper = keeper_name
            ; author = author_id; bot = bot_user_id; binding = resolution.bound }
          in
          match Model_menu.handle menu ~origin ~author_is_user_message ~message_id
                  ~reply_channel:message_reference_channel_id
                  ~reply_message:message_reference_message_id
                  ~reply_author:referenced_message_author_id
                  ~has_attachments:(attachments <> [] || not (Discord_message_body.is_empty rich_content))
                  ~render raw_content with
          | Ordinary -> ordinary ()
          | Ignore -> None
          | Notice content -> local content (Model_menu.notice_posted menu)
          | Menu { content; posted } -> local content posted
          | Confirmed { question; question_message_id; choice } ->
            let model_choice : Keeper_chat_operation_payload.discord_selection =
              { question_message_id; preferred = choice }
            in
            submit (Model_control (Model_menu.notice_posted menu))
              ~route:(Model_confirmation_route { explicit_mentions_bot })
              ~dispatch:(fun delivery -> select ~model_choice ~delivery)
              ~content:question ~text:question ~rich_omitted:false ~authored_text:question
    in
    let outcome =
      match Keeper_discord_passive_inbox.with_active_admission active_message
              (fun permission -> Ok (decide permission)) with
      | Ok (Some _ as action) when Keeper_discord_passive_inbox.active_current active_message -> action
      | Ok _ | Error _ -> None
    in
    match Option.map (fun run -> run ()) outcome with
    | None -> None
    | Some (outcome, purpose) -> Some (fun () ->
     let posted id = match purpose with
       | Ordinary_turn | Unconfirmed_question -> ()
       | Model_control receipt -> receipt id
     in
     match outcome with
     | Error gate_err ->
       let notify content =
         match post ~channel_id ~reply_to_message_id:message_id ~content with
         | Ok id ->
           posted id;
           Discord_observability.record_reply Discord_observability.Reply_send_ok
         | Error e ->
           Discord_observability.record_reply Discord_observability.Reply_send_failed;
           Log.Server.error "discord send failure notice failed (channel=%s): %s"
             channel_id (Format.asprintf "%a" State.pp_send_error e)
       in
       (match gate_err with
        | Channel_gate.Dispatch_unavailable ->
          Discord_observability.record_inbound_dispatch Discord_observability.Dispatch_unavailable;
          notify (Printf.sprintf "⚠️ `%s` 오프라인" keeper_name)
        | Channel_gate.Validation _ | Channel_gate.Keeper_error _ | Channel_gate.Internal _ ->
          Discord_observability.record_inbound_dispatch Discord_observability.Gate_error;
          Log.Server.warn "discord inbound -> keeper failed (channel=%s keeper=%s): %s"
            channel_id keeper_name (Channel_gate.gate_error_to_string gate_err);
          (* Never re-arm a consumed menu on an ambiguous owner result. *)
          match purpose, gate_err with
          | Ordinary_turn, _ | Model_control _, Dispatch_unavailable -> ()
          | Model_control _, Validation _ ->
            notify "질문을 접수하지 못했어요. 내용을 확인하고 `/모델`로 다시 시작하세요."
          | Unconfirmed_question, _ | Model_control _, (Keeper_error _ | Internal _) ->
            notify "질문이 접수됐는지 확인할 수 없어요. 중복 실행을 피하려면 다시 보내기 전에 운영자에게 이 답글을 보여 주세요.")
     | Ok { message_request = Some request; _ } ->
       (* The queue took the message and [content] only says so; the turn posts
          its answer when it runs. The sender's message is marked instead. *)
       (match react ~authorize ~channel_id ~message_id with
        | Ok () ->
          Discord_observability.record_inbound_dispatch
            Discord_observability.Receipt_reacted
        | Error detail ->
          Discord_observability.record_inbound_dispatch
            Discord_observability.Receipt_reaction_error;
          Log.Server.warn
            "discord receipt reaction failed (channel=%s keeper=%s operation=%s): %s"
            channel_id keeper_name request.request_id detail)
     | Ok ({ message_request = None; _ } as out) ->
       if String.equal out.content "" then begin
                  Discord_observability.record_inbound_dispatch
           Discord_observability.Empty_reply;
         Discord_observability.record_reply Discord_observability.Reply_empty
       end
       else
         (match
            post ~channel_id ~reply_to_message_id:message_id ~content:out.content
          with
          | Ok id ->
            posted id;
            Discord_observability.record_inbound_dispatch
              Discord_observability.Reply_sent;
            Discord_observability.record_reply
              Discord_observability.Reply_send_ok
          | Error e ->
            Discord_observability.record_inbound_dispatch
              Discord_observability.Reply_send_error;
            Discord_observability.record_reply
              Discord_observability.Reply_send_failed;
            Log.Server.error "discord send_message failed (channel=%s): %s"
              channel_id
              (Format.asprintf "%a" State.pp_send_error e)))

(* Everything but a message: [submit_event] routes messages by binding. *)
let accept_control_event (ev : Gw.gateway_event) =
  match ev with
  | Gw.Ready { bot_user_id; bot_user_name; guild_ids; _ } ->
    State.record_ready ~bot_user_id ~bot_user_name ~guild_ids;
    Log.Server.info "Discord gateway READY (bot_user_id=%s)" bot_user_id
  | Gw.Message_create _ | Gw.Reaction_add _ -> ()
  | Gw.Thread_tracked { thread_id; parent_channel_id } ->
    State.register_thread ~thread_id ~parent_channel_id;
    Log.Server.info
      "Discord thread registered: %s -> parent %s (total=%d)"
      thread_id parent_channel_id
      (State.registered_thread_count ())
  | Gw.Threads_bulk_tracked { threads } ->
    List.iter (fun (tid, pid) -> State.register_thread ~thread_id:tid ~parent_channel_id:pid) threads;
    Log.Server.info
      "Discord guild threads bulk registered: %d threads (total=%d)"
      (List.length threads)
      (State.registered_thread_count ())
  | Gw.Thread_removed { thread_id } ->
    State.unregister_thread ~thread_id;
    Log.Server.info
      "Discord thread removed: %s (total=%d)"
      thread_id
      (State.registered_thread_count ())
  | Gw.Ignored _ -> ()
;;

(* Reading a message must not admit it. Passive admission runs inside the
   inbox owner guards and can redact the candidate before committing it. *)
type unmentioned_message =
  { content : string
  ; conversation : Keeper_external_attention.conversation_ref
  ; thread_id : string option
  ; display_name : string option
  ; admit : redact:(string -> string) -> refresh:(string -> string) -> content:string ->
      (Keeper_external_attention.item, original_error) result
  ; confirm : unit -> (Keeper_external_attention.item, string) result
  }

let read_unmentioned_message ~(resolution : State.keeper_binding_resolution)
      ~route ~reserved ~channel_name_of ~base_dir ~channel_id ~guild_id ~message_id
      ~author_id ~author_is_user_message ~author_name ~guild_nickname ~rich_content
      ~raw_content ~resolved_mentions ~bot_user_id ~attachments =
  let open Result.Syntax in
  let keeper_name = resolution.State.keeper_name in
  let channel_name = channel_name_of ~base_dir ~channel_id in
  let conversation, thread_id =
    discord_conversation ~guild_id ~channel_id ~channel_name
      ~parent_channel_id:resolution.parent_channel_id
  in
  let check admission =
    let* item, _ = check_author ~author_id ~author_is_user_message admission in
    Ok item
  in
  let recover () =
    let* existing = original_attention ~base_dir ~keeper_name ~conversation ~guild_id
        ~channel_id ~message_id ~author_id ~route |> Result.map_error original_error_detail in
    match existing with
    | None -> Ok None
    | Some admission -> check admission |> Result.map Option.some
  in
  let confirm () =
    let* existing = recover () in
    match existing with
    | Some item -> Ok item
    | None -> Error "Discord message has no original attention"
  in
  let validate (message : unmentioned_message) =
    (* Check the whole admitted body, including the lines of a captionless
       photo. A retry can omit every one of the original attachments. *)
    if String.equal (String.trim message.content) "" then
      Error Discord_observability.Ambient_dropped_empty
    else if String.length message.content > Channel_gate.max_content_length () then
      Error Discord_observability.Ambient_dropped_too_long
    else Ok message
  in
  let incoming () =
    if reserved then Error Discord_observability.Ambient_ignored_by_binding
    else
    let authored_content =
      render_for_keeper ~base_dir ~bot_user_id ~keeper_name ~resolved_mentions raw_content
    in
    let Discord_gateway_state.{ text; content; rich_omitted } =
      Discord_gateway_state.inbound_body ~max_bytes:(Channel_gate.max_content_length ())
        ~authored_content ~rich_content ~attachments
    in
    let display_name = message_author_name ~author_name guild_nickname in
    let authored_text = match route with
      | Passive_route -> None
      | Wake_route | Triggered_route _ | Model_confirmation_route _ -> Some authored_content
    in
    let admit ~redact =
      (* A passive admission can wait in process. Complete the transformation
         here so only redacted facts, never a gateway event, URL or redaction
         snapshot, can be captured by its returned function. *)
      let text = redact text and authored_text = Option.map redact authored_text in
      let display_name = Option.map redact display_name in
      let author_name = Option.map redact author_name in
      let channel_name = Option.map redact channel_name in
      let attachments = attention_attachments ~redact ~author_is_user_message attachments in
      fun ~refresh ~content ->
        (* The attention writer refreshes the activity text and file metadata.
           Refresh the transcript preview and display labels here too. *)
        let conversation, _ = discord_conversation ~guild_id ~channel_id
            ~channel_name:(Option.map refresh channel_name)
            ~parent_channel_id:resolution.parent_channel_id in
        let* admission =
          record_external_attention ~resolution ~base_dir ~keeper_name ~guild_id ~channel_id ~conversation
            ~message_id ~author_id ~author_name:(Option.map refresh author_name)
            ~display_name:(Option.map refresh display_name) ~content:(refresh content)
            ~text ~rich_omitted ~attachments ~authored_text ~mentions_bot:false ~author_is_user_message
            ~route ~urgency:Keeper_external_attention.Ambient
        in
        check admission |> Result.map_error (fun detail -> Incompatible detail)
    in
    validate { content; conversation; thread_id; display_name; admit; confirm }
  in
  match incoming () with
  | Ok message -> Ok message
  | Error drop ->
    (* A retry missing its sole file cannot create a new row. It can
       finish a prior admission, with that row's author and routing. *)
    match recover () with
    | Error detail ->
      Log.Server.error "discord ambient lookup failed (channel=%s keeper=%s): %s"
        channel_id keeper_name detail;
      Error Discord_observability.Ambient_record_failed
    | Ok None -> Error drop
    | Ok (Some item) ->
      validate
        { content = item.content_preview; conversation = item.conversation; thread_id
        ; display_name = item.actor.display_name; admit = (fun ~redact:_ ~refresh:_ ~content:_ -> Ok item); confirm }
;;

let external_speaker ~author_id ~display_name =
  { Keeper_chat_store.speaker_id = Some author_id
  ; speaker_name = display_name
  ; speaker_authority = Keeper_chat_store.External
  }

let project_wake ~base_dir ~keeper_name ~guild_id ~message_id ~author_id
      ~channel ~still_current (original : Keeper_external_attention.item) =
  let open Result.Syntax in
  let* pending = Deferred.pending ~base_path:base_dir ~keeper_name ~event_id:original.event_id () in
  let* () = still_current () in
  let* id = Keeper_chat_delivery_identity.Request_id.of_string original.event_id in
  let delivery_key = Keeper_chat_delivery_identity.Connector_message id in
  let* appended = Keeper_chat_store.append_user_message_once
      ~base_dir ~keeper_name ~content:original.content_preview ~delivery_key
      ~mention_policy:Keeper_chat_store.Supplied_mentions
      ~extra_mentions:(Keeper_external_attention.authored_mentions original)
      ~surface:original.conversation.surface
      ~conversation_id:original.conversation.conversation_id
      ~external_message_id:message_id ?workspace_id:guild_id
      ~speaker:(external_speaker ~author_id ~display_name:original.actor.display_name)
      ()
  in
  let* () = Keeper_chat_store.confirm_user_append
      ~base_dir ~keeper_name ~delivery_key appended in
  (* An existing transcript slot can still be missing its durable
     stimulus. Retry delivery with the same event key in both cases. *)
  let* () = still_current () in
  let* () = Server_connector_attention_delivery.deliver ~base_path:base_dir
    ~keeper_name ~event_id:original.event_id ~channel
  in
  match pending with
  | [] -> Ok ()
  | [held] -> Deferred.retire ~base_path:base_dir held
  | _ :: _ :: _ -> Error "multiple Discord wake claims"
;;

(* A bound message that does not start a turn, on a row that wakes the
   Keeper, is still conversation the Keeper sits in: persist a single user
   line and queue it for the Keeper to judge. *)
let handle_ambient ~(resolution : State.keeper_binding_resolution) ~active_message ~base_dir ~reserved
      ~(channel_id : string) ~(guild_id : string option) ~(message_id : string)
      ~(author_id : string) ~(author_name : string option)
      ~guild_nickname
      ~author_is_user_message
      ~rich_content
      ~(raw_content : string)
      ~(resolved_mentions : Discord_gateway_state.resolved_mention list)
      ~(bot_user_id : string option)
      ~(attachments : Discord_gateway_state.inbound_attachment list) () =
    let keeper_name = resolution.State.keeper_name in
    match
      read_unmentioned_message ~resolution ~route:Wake_route ~reserved
        ~channel_name_of:resolve_channel_name ~message_id ~author_id ~author_is_user_message
        ~base_dir ~channel_id ~guild_id ~author_name ~guild_nickname ~rich_content
        ~raw_content ~resolved_mentions ~bot_user_id ~attachments
    with
    | Error outcome -> Discord_observability.record_ambient outcome
    | Ok { content; thread_id; admit; confirm; _ } ->
      let project () =
        let open Result.Syntax in
        let* channel =
          Keeper_continuation_channel.discord ~guild_id ~channel_id
            ~parent_channel_id:resolution.parent_channel_id ~thread_id
            ~reply_to_message_id:message_id ~user_id:author_id ()
        in
        let* original =
          Keeper_discord_passive_inbox.with_active_admission active_message
            (function
              | Confirm_only -> confirm ()
              | May_record ->
                admit ~redact:Fun.id ~refresh:Fun.id ~content
                |> Result.map_error original_error_detail)
        in
        let still_current () =
          if Keeper_discord_passive_inbox.active_current active_message then Ok ()
          else Error "Discord wake owner or binding changed"
        in
        project_wake ~base_dir ~keeper_name ~guild_id ~message_id ~author_id
          ~channel ~still_current original
      in
      (match project () with
       | Ok () -> Discord_observability.record_ambient Discord_observability.Ambient_recorded
       | Error detail ->
         Log.Server.error "discord ambient admission failed (channel=%s keeper=%s): %s"
           channel_id keeper_name detail;
         Discord_observability.record_ambient Discord_observability.Ambient_record_failed)
;;

(* The ordered dispatch worker commits each redacted passive payload before
   invoking the next callback. The Keeper lane or a reader projects the receipt. *)
let retain_passive ~(resolution : State.keeper_binding_resolution) ~base_dir ~reserved
      ~current_owner
      ~channel_id ~guild_id ~message_id ~author_id ~author_name ~guild_nickname
      ~author_is_user_message ~rich_content ~raw_content ~resolved_mentions ~bot_user_id ~attachments =
    let keeper_name = resolution.State.keeper_name in
    match
      read_unmentioned_message ~resolution ~route:Passive_route ~reserved
        ~channel_name_of:recall_channel_name ~message_id ~author_id ~author_is_user_message
        ~base_dir ~channel_id ~guild_id ~author_name ~guild_nickname ~rich_content
        ~raw_content ~resolved_mentions ~bot_user_id ~attachments
    with
    | Error outcome ->
      Discord_observability.record_ambient outcome;
      None
    | Ok { content; conversation; thread_id = _; display_name; admit; confirm } ->
      let confirm () = confirm () |> Result.map ignore in
      let prepare ~redact ({ content; _ } : Keeper_discord_passive_inbox.message) =
        let commit = admit ~redact in
        fun ~refresh ->
          let open Result.Syntax in
          let* original = commit ~refresh ~content in
          Ok { Keeper_discord_passive_inbox.surface = original.conversation.surface
             ; content = original.content_preview; display_name = original.actor.display_name }
      in
      let reauthorize () =
        match State.current_binding ~base_path:base_dir ~channel_id ~guild_id
                ~parent_channel_id:resolution.parent_channel_id with
        | Error error -> Error (Unavailable (State.binding_lookup_error_to_string error))
        | Ok (Some binding) when binding = resolution -> Ok ()
        | Ok None | Ok (Some _) -> Error (Incompatible "Discord passive binding changed")
      in
      (match
         Keeper_discord_passive_inbox.retain ~base_path:base_dir ~keeper_name ~current_owner
           ~attention:{ prepare; reauthorize; author_is_user_message; confirm }
           ~conversation_id:conversation.conversation_id ~message_id
           ~surface:conversation.surface ~author_id ~display_name ~content
       with
       | Error detail ->
         Log.Server.error
           "discord passive receipt failed (channel=%s keeper=%s): %s"
           channel_id keeper_name detail;
         Discord_observability.record_ambient Discord_observability.Ambient_record_failed;
         None
       | Ok _ -> Some conversation.conversation_id)
;;

let reaction_text ~emoji ~message_id ~message_author_id ~bot_user_id =
  let own =
    match message_author_id, bot_user_id with
    | Some author, Some bot when String.equal author bot ->
      ", which this bot account posted"
    | Some _, (Some _ | None) | None, (Some _ | None) -> ""
  in
  Printf.sprintf "reacted %s to message_id %s%s" emoji message_id own
;;

let retain_reaction ~(resolution : State.keeper_binding_resolution) ~base_dir
      ~current_owner ~channel_id ~guild_id ~message_id ~user_id ~reactor_name
      ~emoji ~message_author_id ~bot_user_id =
  let conversation, _thread_id =
    discord_conversation ~guild_id ~channel_id
      ~channel_name:(recall_channel_name ~base_dir ~channel_id)
      ~parent_channel_id:resolution.parent_channel_id
  in
  let display_name =
    match reactor_name with
    | Some _ -> reactor_name
    | None ->
      Keeper_connector_names.recall ~base_dir ~connector:State.channel
        ~scope:Keeper_connector_names.Person ~id:user_id
  in
  let content = reaction_text ~emoji ~message_id ~message_author_id ~bot_user_id in
  Keeper_discord_passive_inbox.retain_reaction ~base_path:base_dir
    ~keeper_name:resolution.keeper_name ~current_owner ~conversation_id:conversation.conversation_id
    ~message_id ~surface:conversation.surface ~user_id ~display_name ~emoji ~content
  |> Result.map (fun _ -> conversation.conversation_id)
;;

let replay_passive ~base_dir ~keeper_name ~current_owner ~scope observed =
  match Keeper_discord_passive_inbox.replay_if_owned ~base_path:base_dir
          ~keeper_name ~scope ~current_owner with
  | Ok Keeper_discord_passive_inbox.Replayed -> Discord_observability.record_ambient observed
  | Ok Owner_changed -> ()
  | Error detail ->
    Log.Server.error "discord passive replay failed (keeper=%s): %s" keeper_name detail;
    Discord_observability.record_ambient Discord_observability.Ambient_record_failed
;;

let submit_ingress ingress ~lane ~event_id run =
  match Connector_ingress_lane.submit ingress ~lane ~event_id run with
  | Ok () -> ()
  | Error error ->
    Log.Server.error
      "Discord ingress submission rejected lane=%s event=%s: %s"
      (Connector_ingress_lane.lane_to_string lane)
      (Connector_ingress_lane.event_id_to_string event_id)
      (Connector_ingress_lane.submit_error_to_string error)
;;

(* The stable Keeper ID survives a normal restart. Older metadata without
   an ID is still scoped to the local transcript lifetime. Missing or
   unreadable metadata cannot identify the recipient. *)
let capture_keeper ~base_dir ~keeper_name =
  let path = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:base_dir)
      (Keeper_runtime_root_entry.keeper_basename ~keeper_name Metadata) in
  let identity () =
    match Keeper_registry.get ~base_path:base_dir keeper_name with
    | Some current -> Some current.meta.keeper_id
    | None ->
      (match Keeper_meta_store.read_meta_file_path_read_only ~ownership_root:base_dir path with
       | Ok (Some meta) when String.equal meta.name keeper_name -> Some meta.keeper_id
       | Ok (Some _ | None) | Error _ -> None)
  in
  match identity () with
  | None -> Fun.const false
  | Some expected -> fun () -> Option.exists (Option.equal Keeper_id.Uid.equal expected) (identity ())
;;

(* The initial binding decides the turn, the record or the drop. A delayed
   delivery can lose this route but cannot switch to another one.
   [passed_connector_policy] is the state machine's verdict, including
   a message no row answers for. *)
let submit_message ?deliver ?(react = react_with_receipt) ~current_installation
      ~models ingress ~dispatch_for_delivery ~passive_owner ~base_dir
      ~passed_connector_policy (ev : Gw.gateway_event) =
  match ev with
  | Gw.Message_create
      { channel_id
      ; message_id
      ; guild_id
      ; author_id
      ; author_name
      ; guild_nickname
      ; rich_content
      ; raw_content
      ; resolved_mentions
      ; bot_user_id
      ; mentions_bot
      ; explicit_mentions_bot
      ; replies_to_bot_with_ping
      ; author_is_bot
      ; author_is_user_message
      ; message_reference_channel_id
      ; message_reference_message_id
      ; referenced_message_author_id
      ; attachments
      ; mention_user_ids = _
      } ->
    remember_channel_guild ~channel_id guild_id;
    (match State.resolve_keeper_for_channel_result ~channel_id ~guild_id with
     | Error error ->
       log_binding_lookup_failure ~channel_id error;
       if passed_connector_policy
       then
         Discord_observability.record_inbound_dispatch
           Discord_observability.Gate_error
       else
         Discord_observability.record_ambient
           Discord_observability.Ambient_binding_store_error
     | Ok None ->
       (* No row answers: the bot may sit in channels it is not bound to. *)
       if passed_connector_policy
       then
         Discord_observability.record_inbound_dispatch
           Discord_observability.Dropped_unbound
       else
         Discord_observability.record_ambient
           Discord_observability.Ambient_dropped_unbound
     | Ok (Some resolution) ->
       let lane =
         Connector_ingress_lane.Keeper_lane resolution.State.keeper_name
       in
       let active_message () =
         let capture_owner () =
           let present = capture_keeper ~base_dir ~keeper_name:resolution.keeper_name in
           fun () ->
             present () &&
             match State.current_binding ~base_path:base_dir ~channel_id ~guild_id
                     ~parent_channel_id:resolution.parent_channel_id with
             | Ok (Some current) -> current = resolution
             | Ok None | Error _ -> false
         in
         Keeper_discord_passive_inbox.active_message ~base_path:base_dir
           ~keeper_name:resolution.keeper_name ~capture_owner ~message_id
           ~conversation_id:(Keeper_discord_conversation.id ~guild_id ~channel_id)
       in
       (* A draft or rejected command has no attention row. Keep its ID
          reserved across edits, but still allow an earlier ordinary
          admission to recover if the first lookup was unavailable. *)
       let control =
         match models with
         | Some { menu; _ } when Model_menu.claimed menu ~message_id -> Claimed
         | Some routing when Model_menu.reserved routing.menu ~bot:bot_user_id
             ~reply_message:message_reference_message_id raw_content -> Reserved routing
         | None | Some _ -> Plain
       in
       if
         message_starts_turn ~resolution ~passed_connector_policy ~channel_id
           ~guild_id ~author_id ~author_is_bot ~author_is_user_message
           ~explicit_mentions_bot ~replies_to_bot_with_ping
       then (
         let post = match models with Some routing -> routing.post | None -> post_reply in
         match
           accept_message_create ~resolution ~active_message:(active_message ()) ~dispatch_for_delivery ~control
             ~current_installation ~post ~react ~channel_id
             ~message_id ~author_id ~guild_id ~base_dir ~author_name
             ~guild_nickname ~rich_content ~raw_content ~resolved_mentions ~bot_user_id
             ~attachments ~mentions_bot ~explicit_mentions_bot
             ~author_is_user_message ~message_reference_channel_id
             ~message_reference_message_id ~referenced_message_author_id ()
         with
         | None -> ()
         | Some accepted_delivery ->
           submit_ingress
             ingress
             ~lane
             ~event_id:{ source = "discord_triggered"; opaque_id = message_id }
             (* DET-OK: override-vs-admitted delivery, both from one typed
                admission — deterministic, not an unknown-input default. *)
             (Option.value deliver ~default:accepted_delivery))
       else (
         let reserved = match control with Plain -> false | Claimed | Reserved _ -> true in
         match resolution.stance.Channel_gate_discord_binding.unmentioned with
         | Channel_gate_discord_binding.Ignore ->
           Discord_observability.record_ambient
             Discord_observability.Ambient_ignored_by_binding
         | Channel_gate_discord_binding.Passive ->
           let keeper_name = resolution.State.keeper_name in
           let current_owner = passive_owner ~base_dir ~keeper_name in
           (match
              retain_passive ~resolution ~base_dir ~reserved ~current_owner ~channel_id ~guild_id
                ~message_id ~author_id ~author_name ~guild_nickname ~author_is_user_message
                ~rich_content ~raw_content ~resolved_mentions ~bot_user_id ~attachments
            with
            | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
            | exception exn ->
              Log.Server.error "discord passive receipt failed: %s" (Printexc.to_string exn);
              Discord_observability.record_ambient Discord_observability.Ambient_record_failed
            | None -> ()
            | Some conversation_id ->
              submit_ingress ingress ~lane
                ~event_id:{ source = "discord_passive"; opaque_id = message_id }
                (fun () ->
                  replay_passive ~base_dir ~keeper_name ~current_owner
                    ~scope:(One { conversation_id; message_id; item = Message })
                    Discord_observability.Ambient_recorded_passive;
                  ignore (resolve_channel_name ~base_dir ~channel_id : string option)))
         | Channel_gate_discord_binding.Wake ->
           let active_message = active_message () in
           submit_ingress
             ingress
             ~lane
             ~event_id:{ source = "discord_ambient"; opaque_id = message_id }
             (fun () ->
                handle_ambient ~resolution ~active_message ~base_dir ~reserved ~channel_id ~guild_id
                  ~message_id ~author_id ~author_name ~guild_nickname
                  ~rich_content ~raw_content ~resolved_mentions ~bot_user_id ~attachments
                  ~author_is_user_message ())))
  | Gw.Reaction_add
      { channel_id
      ; message_id
      ; guild_id
      ; user_id
      ; reactor_name
      ; emoji
      ; message_author_id
      ; bot_user_id
      } ->
    remember_channel_guild ~channel_id guild_id;
    (match State.resolve_keeper_for_channel_result ~channel_id ~guild_id with
     | Error error ->
       log_binding_lookup_failure ~channel_id error;
       Discord_observability.record_ambient
         Discord_observability.Ambient_binding_store_error
     | Ok None ->
       Discord_observability.record_ambient
         Discord_observability.Ambient_dropped_unbound
     | Ok (Some resolution) ->
       (match resolution.stance.Channel_gate_discord_binding.unmentioned with
        | Channel_gate_discord_binding.Ignore ->
          Discord_observability.record_ambient
            Discord_observability.Ambient_ignored_by_binding
        | Channel_gate_discord_binding.Passive
        | Channel_gate_discord_binding.Wake ->
          let keeper_name = resolution.State.keeper_name in
          let current_owner = passive_owner ~base_dir ~keeper_name in
          let retained =
            try
              retain_reaction ~resolution ~base_dir ~current_owner ~channel_id ~guild_id
                ~message_id ~user_id ~reactor_name ~emoji ~message_author_id ~bot_user_id
            with
            | Eio.Cancel.Cancelled _ as exn -> raise exn
            | exn -> Error (Printexc.to_string exn)
          in
          (match retained with
           | Error detail ->
             Log.Server.error
               "discord reaction receipt failed (channel=%s keeper=%s): %s"
               channel_id keeper_name detail;
             Discord_observability.record_ambient Discord_observability.Ambient_record_failed
           | Ok conversation_id ->
             let item = Keeper_discord_passive_inbox.Reaction { user_id; emoji } in
             let opaque_id = Keeper_discord_passive_inbox.event_id ~conversation_id ~message_id item in
             submit_ingress ingress
               ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
               ~event_id:{ source = "discord_reaction"; opaque_id }
               (fun () ->
                  replay_passive ~base_dir ~keeper_name ~current_owner
                    ~scope:(One { conversation_id; message_id; item })
                    Discord_observability.Ambient_recorded_reaction))))
  | Gw.Ready _
  | Gw.Thread_tracked _
  | Gw.Threads_bulk_tracked _
  | Gw.Thread_removed _
  | Gw.Ignored _ ->
    accept_control_event ev
;;

let passive_owner ~base_dir ~keeper_name =
  let same_lifetime = Keeper_discord_passive_inbox.until_purged ~base_path:base_dir ~keeper_name in
  let present = capture_keeper ~base_dir ~keeper_name in
  fun () -> present () && same_lifetime ()
;;

(* A cold start has no in-memory gateway callback. Recheck the original
   owner, channel, parent, binding and actor before touching either sink.
   An unreadable authority is retryable. A proved mismatch retires only
   the captured sequence, never a later delivery under the same name. *)
let replay_deferred ~base_dir ~keeper_name ~current_owner held =
  let open Result.Syntax in
  let base_path = base_dir in
  let unavailable detail = Unavailable detail in
  let message_id = Deferred.message_id held in
  let data = Deferred.candidate held in
  let conversation = data.item.conversation in
  let retire () = Deferred.retire ~base_path held in
  match data.item.actor.actor_id, conversation.surface with
  | Some author_id, Surface_ref.Discord { channel_id; guild_id; parent_channel_id; thread_id; _ } ->
    let authorize () =
      let* same = Deferred.current ~base_path held |> Result.map_error unavailable in
      if not same then Error (Incompatible "Discord recipient replaced")
      else if not (current_owner ()) then Error (Unavailable "Discord recipient unavailable")
      else
        match State.current_binding ~base_path ~channel_id ~guild_id ~parent_channel_id with
        | Error e -> Error (Unavailable (State.binding_lookup_error_to_string e))
        | Ok (Some resolution) when admission_binding resolution = data.binding -> Ok ()
        | Ok (Some _) | Ok None -> Error (Incompatible "Discord binding changed")
    in
    let admit route =
      let* () = authorize () in
      let* current = Deferred.pending ~base_path ~keeper_name ~event_id:data.item.event_id ()
          |> Result.map_error unavailable in
      if current <> [held] then Error (Incompatible "Discord admission was already retired")
      else
        let* original, _ = admit_observation ~base_dir ~keeper_name ~conversation ~guild_id
            ~channel_id ~message_id ~author_id ~author_name:None ~route data in
        Ok original
    in
    let admit_locked route =
      let active = Keeper_discord_passive_inbox.active_message ~base_path ~keeper_name
          ~capture_owner:(fun () -> current_owner)
          ~conversation_id:conversation.conversation_id ~message_id in
      match Keeper_discord_passive_inbox.with_active_admission active
              (fun _ -> Ok (admit route)) with
      | Error detail -> Error (Unavailable detail)
      | Ok outcome -> outcome
    in
    let still_current () = authorize () |> Result.map_error original_error_detail in
    let resume () =
      match data.binding.stance.unmentioned with
      | Channel_gate_discord_binding.Ignore -> Error (Incompatible "Discord binding ignored")
      | Wake ->
        let* channel = Keeper_continuation_channel.discord ~guild_id ~channel_id
            ~parent_channel_id ~thread_id ~reply_to_message_id:message_id ~user_id:author_id ()
            |> Result.map_error (fun detail -> Incompatible detail) in
        let* original = admit_locked Wake_route in
        project_wake ~base_dir ~keeper_name ~guild_id ~message_id ~author_id
          ~channel ~still_current original |> Result.map_error unavailable
      | Passive ->
        let* original = admit_locked Passive_route in
        let current_owner () = Result.is_ok (authorize ()) in
        let prepare ~redact:_ _ ~refresh:_ =
          let* () = authorize () in
          Ok { Keeper_discord_passive_inbox.surface = original.conversation.surface
             ; display_name = original.actor.display_name; content = original.content_preview } in
        let attention : Keeper_discord_passive_inbox.attention =
          { prepare; author_is_user_message = data.user_message; reauthorize = authorize
          ; confirm = still_current } in
        let* _ = Keeper_discord_passive_inbox.retain ~base_path ~keeper_name ~current_owner
            ~attention ~conversation_id:conversation.conversation_id ~message_id ~author_id
            ~surface:original.conversation.surface ~display_name:original.actor.display_name
            ~content:original.content_preview |> Result.map_error unavailable in
        Ok ()
    in
    (match resume () with
     | Ok () -> Ok ()
     | Error (Unavailable detail) -> Error detail
     | Error (Incompatible _) -> retire ())
  | None, _ | Some _, (Dashboard _ | Slack _ | Webhook _ | Agent | Broadcast | Gate _) ->
    Error "deferred Discord admission has no actor or Discord surface"
;;

let replay_pending_passive ~base_dir =
  match Keeper_discord_passive_inbox.pending_keepers ~base_path:base_dir with
  | Error detail -> Log.Server.warn "discord passive inbox: %s" detail
  | Ok keepers ->
    List.iter
      (fun keeper_name ->
         let current_owner = passive_owner ~base_dir ~keeper_name in
         let report detail =
           Log.Server.warn "discord inbox replay failed (keeper=%s): %s" keeper_name detail in
         (match Deferred.pending ~base_path:base_dir ~keeper_name () with
          | Error detail -> report detail
          | Ok pending ->
            List.iter (fun held ->
              replay_deferred ~base_dir ~keeper_name ~current_owner held
              |> Result.iter_error report) pending);
         Keeper_discord_passive_inbox.replay_if_owned ~base_path:base_dir
           ~keeper_name ~scope:All ~current_owner |> Result.iter_error report)
      keepers
;;

let submit_triggered_event ?deliver ?react ~current_installation ~models ~passive_owner
      ingress ~dispatch_for_delivery ~base_dir ev =
  submit_message ?deliver ?react ~current_installation ~models ingress
    ~dispatch_for_delivery ~passive_owner ~base_dir
    ~passed_connector_policy:true ev
;;

let submit_ambient_event ?deliver ~current_installation ~models ~passive_owner
      ingress ~dispatch_for_delivery ~base_dir ev =
  submit_message ?deliver ~current_installation ~models ingress
    ~dispatch_for_delivery ~passive_owner ~base_dir
    ~passed_connector_policy:false ev
;;

module For_testing = struct
  let receipt_emoji = receipt_emoji
  let submit_triggered_event ?deliver ?(current_installation = fun () -> false) ?react ?models =
    submit_triggered_event ?deliver ?react ~current_installation ~models ~passive_owner
  let submit_ambient_event ?deliver ?models =
    submit_ambient_event ?deliver ~current_installation:(fun () -> false) ~models ~passive_owner
  let discord_channel_directory_entry = discord_channel_directory_entry
  let discord_channel_directory_entries = discord_channel_directory_entries
  let discord_member_directory_page = discord_member_directory_page
  let discord_guild_role_entries = discord_guild_role_entries
  let discord_message_people_entries = discord_message_people_entries
end

(* ---------------------------------------------------------------- *)
(* Supervised lifecycle & Start                                     *)
(* ---------------------------------------------------------------- *)

exception Gateway_stopped

type host_runtime = {
  sw : Eio.Switch.t;
  env : Eio_unix.Stdenv.base;
  clock : float Eio.Time.clock_ty Eio.Resource.t;
  state : Mcp_server.server_state;
  mutable ingress : Connector_ingress_lane.t option;
}

type fiber_controller = {
  generation : int;
  host_sw : Eio.Switch.t;
  cancel : unit -> unit;
  done_p : unit Eio.Promise.t;
}

let controller_mu = Stdlib.Mutex.create ()
let lifecycle_mu = Eio.Mutex.create ()
let host_runtime_ref : host_runtime option ref = ref None
let active_controller : fiber_controller option ref = ref None
let next_controller_gen = Atomic.make 0
let last_enabled_commit_order : Runtime.config_commit_order option ref = ref None

(* Serialize owner-domain lifecycle transitions ([start], [set_enabled],
   [reload_credentials]) without poisoning the mutex on exception or failing
   outside an Eio fiber in unit tests. *)
let with_lifecycle_lock f =
  if Eio_guard.is_eio_fiber () then Eio.Mutex.use_ro lifecycle_mu f else f ()
;;

let release_host_runtime (host : host_runtime) =
  let controller =
    Stdlib.Mutex.protect controller_mu (fun () ->
      (match !host_runtime_ref with
       | Some current when current == host -> host_runtime_ref := None
       | Some _ | None -> ());
      match !active_controller with
      | Some ctrl when ctrl.host_sw == host.sw ->
        active_controller := None;
        Some ctrl
      | Some _ | None -> None)
  in
  (* Runs inside [Eio.Switch.on_release]: cancel only, never await [done_p]. *)
  Option.iter (fun ctrl -> ctrl.cancel ()) controller
;;

let stop_controller () =
  let previous =
    Stdlib.Mutex.protect controller_mu (fun () ->
      let prev = !active_controller in
      active_controller := None;
      prev)
  in
  Option.iter
    (fun ctrl ->
       ctrl.cancel ();
       Eio.Promise.await ctrl.done_p)
    previous
;;

let ensure_ingress (host : host_runtime) =
  match host.ingress with
  | Some ingress -> ingress
  | None ->
    let ingress =
      Connector_ingress_lane.create
        ~sw:host.sw
        ~on_failure:(fun failure ->
          Log.Server.error
            "Discord ingress callback failed lane=%s event=%s: %s"
            (Connector_ingress_lane.lane_to_string failure.lane)
            (Connector_ingress_lane.event_id_to_string failure.event_id)
            (Connector_ingress_lane.failure_reason_to_string failure.reason))
        ()
    in
    host.ingress <- Some ingress;
    ingress
;;

(* This runs on the socket switch, outside both the dispatch FIFO and the
   Keeper lane. Acknowledge first, then consult the live binding and log. *)
let respond_to_interaction ~clock ~token ~base_path interaction =
  let module Answer = Keeper_ask_interaction in
  match Discord_interaction.acknowledge ~clock interaction with
  | Complete -> ()
  | Unconfirmed -> Log.Discord.warn "Discord question acknowledgement unconfirmed"
  | Deferred submission ->
    let channel_id = submission.channel_id in
    let binding () =
      match Discord_interaction.parent_channel_id interaction with
      | Some _ as parent_channel_id ->
        State.resolve_keeper_for_recorded_channel_result ~channel_id ~parent_channel_id
          ~guild_id:submission.guild_id
      | None -> State.resolve_keeper_for_channel_result ~channel_id ~guild_id:submission.guild_id
    in
    let current () = State.current_installation ~base_path ~token in
    let recheck keeper_name () =
      if not (current ()) then Ok false
      else
        match binding () with
        | Error error ->
          log_binding_lookup_failure ~channel_id error;
          Error ()
        | Ok None -> Ok false
        | Ok (Some active) -> Ok (String.equal active.keeper_name keeper_name && current ())
    in
    let outcome, authorize =
      match binding () with
      | Error error ->
        log_binding_lookup_failure ~channel_id error;
        Answer.Retry, (fun () -> false)
      | Ok None -> Answer.Not_this_message, (fun () -> false)
      | Ok (Some route) ->
        let keeper_name = route.keeper_name in
        let bound = recheck keeper_name in
        Answer.discord ~base_path ~keeper_name ~bound ~now:(Eio.Time.now clock) submission,
        (fun () -> Result.value ~default:false (bound ()))
    in
    let notice = Answer.notice outcome in
    let notify () =
      if current () && not (Discord_interaction.notify ~clock interaction ~text:notice)
      then Log.Discord.warn "Discord question notice failed"
    in
    if Answer.closed outcome then (
      match Discord_rest_client.settle_question ~authorize:(fun () -> Discord_rest_client.permission (authorize ())) ~clock ~token ~channel_id
              ~message_id:submission.message_id ~body:submission.body ~notice with
      | Ok () ->
        if not (Discord_question.notice_fits ~body:submission.body ~notice) then notify ()
      | Error _ ->
        Log.Discord.warn "Discord question settled but message edit failed";
        notify ())
    else notify ()
;;

let start_supervised_gateway (host : host_runtime) ~token =
  if Option.is_some (Eio.Switch.get_error host.sw) then ()
  else begin
    stop_controller ();
    if Option.is_some (Eio.Switch.get_error host.sw) then ()
    else begin
      (* An override left on the params surface outlives a restart, so what this
         gateway judges by is the param, not [configured] alone. *)
      let policy = current_trigger_policy () in
      let ingress = ensure_ingress host in
      let capture ~keeper_name =
        let snapshot = Runtime.keeper_dispatch_snapshot ~keeper_name in
        fun () -> Runtime.same_keeper_dispatch snapshot (Runtime.keeper_dispatch_snapshot ~keeper_name)
      in
      let menu = Model_menu.create ~now:(fun () -> Eio.Time.now host.clock)
                   ~capture ~available:Keeper_model_choice.available in
      let models_for_config config =
        let select ~model_choice ~delivery =
          Gate_keeper_backend.accept_connector_with_model
            ~model_choice ~delivery ~clock:host.clock ~config
        in
        Some { menu; select; post = post_reply }
      in
      let current_installation config () =
        State.current_installation ~base_path:config.Workspace.base_path ~token
      in
      let dispatch_for_config config delivery =
        Gate_keeper_backend.accept_connector ~delivery ~clock:host.clock ~config
      in
      let policy_label = Discord_gateway_state.trigger_policy_to_string policy in
      Log.Server.info
        "starting in-process Discord gateway (policy=%s, intents=%d)"
        policy_label
        (Gw.intents_bitmask default_intents);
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
      let controller = { generation; host_sw = host.sw; cancel; done_p } in
      Stdlib.Mutex.protect controller_mu (fun () ->
        active_controller := Some controller);
      let is_stopped () = Atomic.get stopped in
      let clear_if_current () =
        Stdlib.Mutex.protect controller_mu (fun () ->
          match !active_controller with
          | Some current when current.generation = generation ->
            active_controller := None
          | Some _ | None -> ())
      in
      try
        Eio.Fiber.fork ~sw:host.sw (fun () ->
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
                            | None -> Eio.Switch.fail child_sw Gateway_stopped));
                    if is_stopped () then Eio.Switch.fail child_sw Gateway_stopped;
                    (* Yield after wiring the child switch so hot-reload callers return
                       immediately instead of waiting for opening network I/O. *)
                    Eio.Fiber.yield ();
                    if is_stopped () then Eio.Switch.fail child_sw Gateway_stopped
                    else begin
                      try
                        Gw.run
                          ~sw:child_sw ~env:host.env ~token
                          ~intents:default_intents
                          ~trigger_policy:current_trigger_policy
                          ~on_phase_change:(fun () ->
                            Gate_connector_announce.changed ~connector_id:State.connector_id)
                          ~on_interaction:(fun interaction ->
                            let config = Mcp_server.workspace_config host.state in
                            respond_to_interaction ~clock:host.clock ~token ~base_path:config.base_path interaction)
                          ~on_event:(fun ev ->
                            let config = Mcp_server.workspace_config host.state in
                            submit_triggered_event
                              ~current_installation:(current_installation config)
                              ~models:(models_for_config config)
                              ~passive_owner ingress
                              ~dispatch_for_delivery:(dispatch_for_config config)
                              ~base_dir:config.base_path
                              ev;
                            (* READY must be admitted first: [accept_control_event] publishes
                               the authoritative guild ids that the refresh worker consumes. *)
                            (match ev with
                             | Gw.Ready _ ->
                               request_directory_refresh
                                 ~sw:child_sw ~clock:host.clock ~base_dir:config.base_path
                             | Gw.Message_create _ | Gw.Reaction_add _ | Gw.Thread_tracked _
                             | Gw.Threads_bulk_tracked _ | Gw.Thread_removed _ | Gw.Ignored _ ->
                               ()))
                          ~on_ambient:(fun ev ->
                            let config = Mcp_server.workspace_config host.state in
                            submit_ambient_event
                              ~current_installation:(current_installation config)
                              ~models:(models_for_config config)
                              ~passive_owner ingress
                              ~dispatch_for_delivery:(dispatch_for_config config)
                              ~base_dir:config.base_path
                              ev)
                          ()
                      with
                      | Eio.Cancel.Cancelled _ as e -> raise e
                      | exn ->
                        if not (is_stopped ()) then
                          Log.Server.error
                            "in-process Discord gateway crashed: %s"
                            (Printexc.to_string exn)
                    end)
                with
                | Gateway_stopped ->
                  Log.Server.info "stopped in-process Discord gateway"
                | Eio.Exn.Multiple exns as multi
                  when List.exists (fun (ex, _) -> ex == Gateway_stopped) exns ->
                  if
                    List.exists
                      (fun (ex, _) ->
                         match ex with Eio.Cancel.Cancelled _ -> true | _ -> false)
                      exns
                  then raise multi
                  else Log.Server.info "stopped in-process Discord gateway"
                | Eio.Cancel.Cancelled _ as e -> raise e))
      with
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        clear_if_current ();
        finish_once ();
        Printexc.raise_with_backtrace exn bt
    end
  end
;;

let start_for_host_if_enabled ?commit_order (host : host_runtime) =
  let base_path = (Mcp_server.workspace_config host.state).Workspace.base_path in
  match resolved_trigger_policy_for_base_path ~base_path with
  | Error error ->
    let detail = trigger_policy_load_error_to_string error in
    State.record_startup_error detail;
    Log.Server.error
      "Discord trigger-policy configuration rejected; gateway not started (%s)"
      detail;
    Error detail
  | Ok configured ->
    apply_trigger_policy ?commit_order configured;
    State.clear_startup_error ();
    match Env_config_discord.connector_state () with
    | Env_config_discord.Invalid_configuration detail ->
      State.record_startup_error detail;
      Log.Server.error "%s; Discord gateway not started" detail;
      Error detail
    | Env_config_discord.Disabled ->
      Log.Server.info "Discord connector disabled by [discord] enabled=false";
      Ok ()
    | Env_config_discord.Enabled ->
      (match bot_token_opt () with
       | None ->
         Log.Server.warn
           "DISCORD_BOT_TOKEN is unset; in-process Discord gateway not started";
         Ok ()
       | Some token ->
         start_supervised_gateway host ~token;
         Ok ())
;;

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
          Env_config_discord.configure_connector Env_config_discord.Enabled;
          let host_opt =
            Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
          in
          match host_opt with
          | None ->
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Ok ()
          | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            Error "Discord gateway host switch is shutting down"
          | Some host ->
            let already_running =
              Stdlib.Mutex.protect controller_mu (fun () -> Option.is_some !active_controller)
            in
            let res =
              if already_running then (
                State.clear_startup_error ();
                Ok ())
              else start_for_host_if_enabled ?commit_order host
            in
            Gate_connector_announce.changed ~connector_id:State.connector_id;
            res
        end else begin
          Env_config_discord.configure_connector Env_config_discord.Disabled;
          stop_controller ();
          State.clear_identity ();
          State.clear_startup_error ();
          Gate_connector_announce.changed ~connector_id:State.connector_id;
          Ok ()
        end
      end))
;;

let reload_credentials () =
  Eio_context.run_on_owner_domain (fun () ->
    with_lifecycle_lock (fun () ->
      stop_controller ();
      State.clear_identity ();
      match Env_config_discord.connector_state () with
      | Env_config_discord.Disabled | Env_config_discord.Invalid_configuration _ ->
        Ok ()
      | Env_config_discord.Enabled ->
        (match bot_token_opt () with
         | None -> Ok ()
         | Some _ ->
           let host_opt =
             Stdlib.Mutex.protect controller_mu (fun () -> !host_runtime_ref)
           in
           match host_opt with
           | None -> Ok ()
           | Some host when Option.is_some (Eio.Switch.get_error host.sw) ->
             Error "Discord gateway host switch is shutting down"
           | Some host ->
             let res = start_for_host_if_enabled host in
             Gate_connector_announce.changed ~connector_id:State.connector_id;
             res)))
;;

let start ~sw ~env ~clock ~state =
  with_lifecycle_lock (fun () ->
    stop_controller ();
    let host = { sw; env; clock; state; ingress = None } in
    Stdlib.Mutex.protect controller_mu (fun () -> host_runtime_ref := Some host);
    Eio.Switch.on_release sw (fun () -> release_host_runtime host);
    ignore (start_for_host_if_enabled host : (unit, string) result))
;;
