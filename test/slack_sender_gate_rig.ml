(* The Slack gateway against a real zone, for the sender gate cases. The
   Operator Keeper [keeper] hears [channel] through its own app, and
   [other_keeper], which is no Operator Keeper, hears [other_channel]
   through its own. The Admin's and a member's Slack accounts are linked
   through ID tokens signed with the shared fixture key. Both channels'
   names are known, so no app asks Slack for them; every ephemeral and
   [users.info] lookup is caught, and so is the hand-off of each receipt
   mark. *)

open Alcotest
open Masc
module F = Masc_test_rbac_fixture
module Gw = Slack_gateway_state

let keeper = "luna"
let channel = "C123"
let other_keeper = "sol"
let other_channel = "C456"
let team = "T0TEAM1"
let host_team = "T0HOST"

(* ---- the Slack side, as test_slack_sender_access plays it ---- *)

let client_id = "fixture-client.slack"
let nonce = "nonce-of-this-link"
let token_now_s = 1_797_206_400

let proof account =
  let claims =
    [ "iss", `String Oidc_slack.issuer
    ; "aud", `String client_id
    ; "nonce", `String nonce
    ; "iat", `Int token_now_s
    ; "exp", `Int (token_now_s + 3600)
    ; "https://slack.com/team_id", `String team
    ; "https://slack.com/user_id", `String account
    ]
  in
  match Ptime.of_float_s (Float.of_int token_now_s) with
  | None -> fail "the clock left the range of Ptime"
  | Some now ->
    (match
       Oidc_slack.verify ~jwks:(Slack_id_token_fixture.jwks ()) ~now ~client_id ~nonce
         (Slack_id_token_fixture.sign claims)
     with
     | Ok identity -> identity
     | Error error -> failf "the fixture token was refused: %s" (Oidc_slack.error_to_string error))
;;

let link (f : F.t) ~person ~account =
  Authz_slack_link.link f.zone ~person
    ~draw:(fun () -> "link-" ^ String.lowercase_ascii account)
    (Slack_account.of_id_token (proof account))
;;

(* ---- the gateway, with what it would send caught ---- *)

type receipt = (Gw.ingress_receipt, Gw.ingress_refusal) result

(* A turn handed to the Keeper's queue. *)
type asked =
  { delivery : Gate_keeper_backend.connector_delivery
  ; operation_id : string
  ; content : string
  }

(* The bot the reactions are for, another bot, and a person [users.info]
   gives no workspace for. Everyone else is a person of [team]. *)
let own_bot = "UOWNBOT"
let robot = "U0ROBOT"
let of_no_workspace = "U0NOWHERE"

type t =
  { fixture : F.t
  ; gateway_base_path : string
        (** The socket opening's root. Saving a Patchbay rule in the RBAC
            fixture can change the test process's adopted workspace. *)
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; channels : Keeper_slack_channel_names.directory
  ; submit : Gw.slack_event -> receipt
        (** Through [keeper]'s registered workspace, with a gateway team. *)
  ; reinstalled : Gw.slack_event -> receipt
        (** Through [keeper]'s own app, in [host_team]. *)
  ; submit_other : Gw.slack_event -> receipt
        (** Through [other_keeper]'s own app, in [host_team]. *)
  ; other_approvals : Keeper_tool_approval_registry.t
        (** The waits reached by [submit_other]. *)
  ; own_app : Gw.slack_event -> receipt  (** Through [keeper]'s own app, in [team]. *)
  ; own_app_thread : ?bot_user_id:string -> Gw.slack_event -> receipt
  ; with_bot : Gw.slack_event -> receipt
        (** Through [keeper]'s own app in [team], whose bot is [own_bot]:
            a channel message there can be offered to a fork. *)
  ; thread : Gw.slack_event -> receipt
        (** A thread reply the trigger policy left to the host. *)
  ; ambient : Gw.slack_event -> receipt
  ; react : reads:Server_slack_reaction_turn.reads -> Gw.slack_event -> receipt
      (** A reaction, through [keeper]'s own app in [team], whose bot is [own_bot]. *)
  ; open_home : user_id:string -> receipt
      (** The Messages tab of [keeper]'s own app, opened in [team]. *)
  ; turns : int ref
  ; asked : asked list ref  (** The same turns, newest first. *)
  ; ephemerals : string list ref  (** Newest first. *)
  ; notice_checks : (unit -> bool) list ref
  ; slack_calls : string list ref
  ; looked_up : string list ref  (** Slack ids [users.info] was asked for. *)
  ; user_directory : Slack_user_directory.t
        (** What [users.info] says: [robot] is a bot, [of_no_workspace] has
            no workspace, everyone else is a person of [team]. *)
  ; resolve :
      Slack_user_directory.t option -> Gw.slack_event -> (Gw.slack_event, Gw.ingress_refusal) result
        (** What every socket event passes before its path
            ({!G.For_testing.with_sender_team}), with the rig's clock. *)
  ; context_cache : Slack_context_cache.t
  ; drain : unit -> unit  (** Runs what both Keepers' lanes hold. *)
  ; kept : unit -> int * int  (** Attention rows and queued stimuli of [keeper]. *)
  ; remembered : string -> string option  (** The name kept on disk for a Slack id. *)
  ; marked : int ref  (** Receipt marks handed to the Keeper's lane. *)
  }

let display_name user_id = "name of " ^ user_id

let with_temp_base f =
  let base =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-slack-sender-gate-%d-%d" (Unix.getpid ()) (Random.bits ()))
  in
  Masc_test_deps.with_workspace base (fun () ->
    Fun.protect ~finally:(fun () -> ignore (Sys.command ("rm -rf " ^ Filename.quote base))) f)
;;

let install_apps ~workspace =
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper, Slack_apps.Starting { bot_token = "xoxb-fixture" }
    ; other_keeper, Slack_apps.Starting { bot_token = "xoxb-fixture-other" } ];
  let claim keeper_name team_id bot_user_id bot_app_id =
    let bot : Slack_app.bot_identity =
      { bot_user_id; team_id; bot_app_id; bot_name = None; team_name = None }
    in
    match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot_app_id) with
    | Ok () -> ()
    | Error _ -> fail "the Keeper's app did not open"
  in
  claim keeper workspace own_bot "AOWN";
  claim other_keeper host_team "UOTHERBOT" "AOTHER"
;;

let with_rig ?(on_lookup = fun () -> ()) ?(profile_id = Fun.id) ?read_profile ?first_notice_error
    ?(read_mention_channel = fun ~channel_id:_ -> fail "unexpected conversations.info") f =
  let previous = Env_config_slack.connector_state () in
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous)
  @@ fun () ->
  Env_config_slack.configure_connector Env_config_slack.Enabled;
  install_apps ~workspace:team;
  with_temp_base @@ fun () ->
  List.iter
    (fun team_id ->
      Keeper_connector_names.remember_slack_channels ~base_dir:(Env_config_core.base_path ()) ~team_id
        [ channel, channel; other_channel, other_channel ])
    [ team; host_team ];
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  F.with_fixture ~operator_keepers:[ keeper ] @@ fun fixture ->
  List.iter
    (fun (person, account) ->
      match link fixture ~person ~account with
      | Ok (_ : Authz_types.Slack_link_id.t) -> ()
      | Error error -> failf "no link was written: %s" (Authz_write.error_to_string error))
    [ fixture.admin_user_id, "U0ADMIN1"; fixture.worker_user_id, "U0MEMBER1" ];
  ignore (F.register_slack_owner ~app_id:"AOWN" fixture ~keeper ~owner:fixture.admin_user_id ~team ~user:"U0ADMIN1");
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> ()) () in
  let clock = Eio.Stdenv.clock env in
  let channels = Keeper_slack_channel_names.open_app ~keeper_name:keeper ~team_id:team in
  Eio.Switch.on_release sw (fun () -> Keeper_slack_channel_names.close channels);
  let mention_channels =
    Server_slack_names.mention_channels ~sw ~directory:channels ~fetch:read_mention_channel
  in
  let base_dir = Env_config_core.base_path () in
  let other_approvals = Keeper_tool_approval_registry.create () in
  let turns = ref 0 in
  let asked = ref [] in
  let dispatch_for_delivery delivery ~channel ~channel_user_id:_ ~channel_user_name:_
      ~channel_workspace_id:_ ~keeper_name ~idempotency_key ~metadata:_ ~content =
    incr turns;
    asked := { delivery; operation_id = idempotency_key; content } :: !asked;
    Gate_protocol.Reply
      { content = "queued"; structured = None; stats = None
      ; message_request =
          Some
            { Gate_protocol.request_id = idempotency_key; destination_type = "keeper"
            ; destination_id = keeper_name; channel; actor_id = None
            ; status = Gate_protocol.Queued; modalities = [ "text" ]; transport = Some channel
            ; metadata = [] } }
  in
  let ephemerals = ref [] in
  let slack_calls = ref [] in
  let notice_checks = ref [] in
  let first_notice_error = ref first_notice_error in
  let post_ephemeral ~authorize ~channel_id:_ ~user_id:_ ?thread_ts:_ ~text () =
    slack_calls := "chat.postEphemeral" :: !slack_calls;
    notice_checks := authorize :: !notice_checks;
    match !first_notice_error with
    | Some error ->
      first_notice_error := None;
      Error error
    | None ->
      ephemerals := text :: !ephemerals;
      Ok ()
  in
  let looked_up = ref [] in
  let user_directory =
    Server_slack_names.user_directory ~sw ~clock
      ~fetch:(fun ~user_id ->
        slack_calls := "users.info" :: !slack_calls;
        looked_up := user_id :: !looked_up;
        on_lookup ();
        match read_profile with
        | Some read -> read ~user_id
        | None ->
          let user_id = profile_id user_id in
          let bot = String.equal user_id robot in
          Ok
            { Slack_rest_client.user_id; name = None; real_name = None
            ; display_name = Some (display_name user_id)
            ; team_id = (if String.equal user_id of_no_workspace then None else Some team)
            ; is_bot = Some bot
            ; profile_bot_id = if bot then Some "B0PARTNER" else None })
  in
  let context_cache = Slack_context_cache.create ~max_entries:16 () in
  let marked = ref 0 in
  let mark () = incr marked in
  let own_app_gateway : Server_slack_gateway_app.gateway_app =
    { keeper_name = keeper; team_id = team; bot_token = "xoxb-fixture" }
  in
  let host_app : Server_slack_gateway_app.gateway_app =
    { keeper_name = keeper; team_id = host_team; bot_token = "xoxb-fixture" }
  in
  let other_app : Server_slack_gateway_app.gateway_app =
    { keeper_name = other_keeper; team_id = host_team; bot_token = "xoxb-fixture-other" }
  in
  let open_home ~user_id =
    Server_slack_event_intake.submit_event
      ~app:own_app_gateway
      ~context_cache
      ingress ~dispatch_for_delivery ~clock ~base_dir
      (Gw.App_home_opened
         { channel_id = "D777"; user_id; tab = "messages"
         ; context_entities = [ Gw.Channel_context { channel_id = channel; team_id = Some team } ]
         ; team_id = Some team })
  in
  let drain_lane keeper_name =
    let done_p, done_r = Eio.Promise.create () in
    match
      Connector_ingress_lane.submit ingress ~lane:(Connector_ingress_lane.Keeper_lane keeper_name)
        ~event_id:{ Connector_ingress_lane.source = "test_barrier"; opaque_id = "drain" }
        (fun () -> Eio.Promise.resolve done_r ())
    with
    | Ok () -> Eio.Promise.await done_p
    | Error error -> fail (Connector_ingress_lane.submit_error_to_string error)
  in
  let kept () =
    let queue =
      match Keeper_registry_event_queue.snapshot_result ~base_path:base_dir keeper with
      | Ok queue -> List.length (Keeper_event_queue.to_list queue)
      | Error detail -> fail detail
    in
    List.length (Keeper_external_attention.load_events ~base_path:base_dir ~keeper_name:keeper), queue
  in
  f
    { fixture
    ; gateway_base_path = base_dir
    ; channels
    ; clock = (clock :> float Eio.Time.clock_ty Eio.Resource.t)
    ; submit =
        Server_slack_event_intake.submit_event ~app:own_app_gateway ~context_cache ~deliver:ignore
          ~user_directory ~post_ephemeral ingress
          ~dispatch_for_delivery ~clock ~base_dir
    ; reinstalled =
        Server_slack_event_intake.submit_event ~app:host_app ~context_cache ~deliver:ignore
          ~user_directory ~post_ephemeral ingress
          ~dispatch_for_delivery ~clock ~base_dir
    ; submit_other =
        Server_slack_event_intake.submit_event ~app:other_app ~context_cache ~deliver:ignore
          ~approval_registry:other_approvals ~user_directory ~post_ephemeral ingress
          ~dispatch_for_delivery ~clock ~base_dir
    ; other_approvals
    ; own_app =
        Server_slack_event_intake.submit_event ~app:own_app_gateway ~context_cache ~deliver:mark ~user_directory
          ~post_ephemeral ingress
          ~dispatch_for_delivery ~clock ~base_dir
    ; own_app_thread =
        (fun ?bot_user_id ->
          Server_slack_event_intake.submit_thread_message ~app:own_app_gateway ~context_cache ~deliver:mark ~user_directory
            ?bot_user_id ~post_ephemeral ingress ~dispatch_for_delivery ~clock ~base_dir)
    ; with_bot =
        Server_slack_event_intake.submit_event ~app:own_app_gateway ~context_cache
          ~bot_user_id:own_bot ~deliver:mark ~user_directory ~mention_channels
          ~post_ephemeral ingress
          ~dispatch_for_delivery ~clock ~base_dir
    ; thread =
        Server_slack_event_intake.submit_thread_message ~app:own_app_gateway ~context_cache
          ~deliver:ignore ~user_directory ~post_ephemeral ingress ~dispatch_for_delivery ~clock
          ~base_dir
    ; ambient =
        Server_slack_event_intake.submit_ambient_event ~app:own_app_gateway
          ~user_directory ingress ~dispatch_for_delivery ~clock ~base_dir
    ; react =
        (fun ~reads ->
          Server_slack_event_intake.submit_event ~app:own_app_gateway ~context_cache ~deliver:ignore
            ~user_directory ~bot_user_id:own_bot ~post_ephemeral ~reaction_reads:reads ingress
            ~dispatch_for_delivery ~clock ~base_dir)
    ; open_home
    ; turns
    ; asked
    ; ephemerals
    ; notice_checks
    ; slack_calls
    ; looked_up
    ; user_directory
    ; resolve =
        (fun user_directory ev ->
          Server_slack_names.with_sender_team ~clock ~keeper_name:keeper ?user_directory ev Result.ok)
    ; context_cache
    ; drain = (fun () -> List.iter drain_lane [ keeper; other_keeper ])
    ; kept
    ; remembered =
        (fun user_id ->
          Keeper_connector_names.slack_person_name ~base_dir ~team_id:(Some team) ~user_id None)
    ; marked
    }
;;

let notice_check rig =
  rig.drain ();
  match !(rig.notice_checks) with
  | [ authorize ] -> authorize
  | [] | _ :: _ -> fail "expected a single queued notice"
;;

(* Exercise the gateway's actual callback on both sides of a 429. Reuse
   the original notice once more to model waiting in the lane. *)
let check_replaced_notice rig ~replace =
  let module Rest = Slack_rest_client in
  let authorize = notice_check rig in
  let pause = { Rest.now = (fun () -> 0.); sleep = (fun _ -> replace ()) } in
  let attempts = ref 0 in
  let post ~timeout_sec:_ =
    incr attempts;
    Ok { Masc_http_client.status = 429; headers = [ "Retry-After", "1" ]; body = "" }
  in
  let withdrawn () =
    match Rest.resend_after_rate_limit ~authorize ~wait:Rest.Wait_once ~pause:(Some pause)
            ~timeout_sec:10. post with
    | Error Rest.Delivery_withdrawn -> true
    | Error _ | Ok _ -> false
  in
  check bool "withdrawn during the wait" true (withdrawn ());
  check bool "withdrawn before the first attempt" true (withdrawn ());
  check int "only the original attempt reached Slack" 1 !attempts
;;

(* A link appended while the log is read-only stops the log, and the zone no
   longer trusts its state until the process starts again. The superuser
   writes whatever the mode is, so a case using this skips under it. *)
let stop_the_log (rig : t) =
  if Unix.geteuid () = 0 then skip ();
  Unix.chmod rig.fixture.log_path 0o400;
  Fun.protect
    ~finally:(fun () -> Unix.chmod rig.fixture.log_path 0o600)
    (fun () ->
      match link rig.fixture ~person:rig.fixture.player_user_id ~account:"U0PLAYER1" with
      | Ok (_ : Authz_types.Slack_link_id.t) -> fail "the read-only log took the link"
      | Error (_ : Authz_write.error) -> ());
  match Authz_zone.read rig.fixture.zone with
  | Error (_ : Authz_zone.uncertain) -> ()
  | Ok (_ : Authz_zone.trusted) -> fail "the zone still trusts its state with the log stopped"
;;

let message ?(channel_id = channel) ?(thread_ts = Some "1710000000.000001")
    ?(conversation = None) ?(team_id = Some team) ?(text = "wake the keeper")
    ?(sender_team_id = Some team) ?(mentions_bot = true) ~user_id ~ts () =
  Gw.Message_create
    { channel_id; thread_ts; user_id; user_name = None
    ; text; blocks = Slack_block_text.none; ts; parent_user_id = None; mentioned_user_ids = []
    ; mentions_bot; bot_id = None; files = []; conversation; team_id
    ; sender_team_id; context_entities = [] }
;;

(* An Admin lets [subject] talk to [keeper], by the grant [draw] names. *)
let grant_guest ?(draw = "guest-grant-1") (rig : t) subject =
  let subject =
    match (subject : Authz_slack_guest_event.subject) with
    | Person { team_id; slack_user_id } ->
      let owner_link = F.slack_owner_link rig.fixture ~keeper in
      Authz_slack_guest_event.By_code { team_id; slack_user_id; owner_link }
    | (Channel _ | By_code _) as subject -> subject
  in
  match
    Authz_slack_guest.grant rig.fixture.zone ~author:rig.fixture.admin_user_id
      ~engine_name:
        (match Authz_types.Engine_name.of_string keeper with
         | Ok name -> name
         | Error (_ : Authz_id.error) -> fail "the Keeper name is no engine name")
      ~subject ~draw:(fun () -> draw)
  with
  | Ok grant_id -> Authz_types.Slack_guest_grant_id.to_string grant_id
  | Error error -> failf "no grant was written: %s" (Authz_write.error_to_string error)
;;

let ignored_label = function
  | Gw.Sender_not_linked -> "sender_not_linked"
  | Gw.Sender_not_allowed -> "sender_not_allowed"
  | Gw.Sender_unjudged -> "sender_unjudged"
  | Gw.Link_code_sent -> "link_code_sent"
  | Gw.Owner_code_sent -> "owner_code_sent"
  | Gw.Guest_code_sent -> "guest_code_sent"
  | Gw.Observational_event -> "observational"
  | Gw.Bot_echo -> "bot_echo"
  | Gw.Bot_thread_reserved -> "bot_thread_reserved"
  | Gw.Empty_message -> "empty_message"
  | Gw.Oversized_message -> "oversized_message"
;;

let receipt_label = function
  | Ok Gw.Durable_accepted -> "durable"
  | Ok (Gw.Intentionally_ignored reason) -> ignored_label reason
  | Error (Gw.Retryable_refusal (_ : string)) -> "retryable"
;;

let notice_of : type paths. paths Server_slack_sender_gate.verdict -> string = function
  | Server_slack_sender_gate.Turned_away { notice = Some text; receipt = _ } -> text
  | Server_slack_sender_gate.Turned_away { notice = None; receipt = _ }
  | Server_slack_sender_gate.Admitted
  | Server_slack_sender_gate.Guest_admitted _ -> fail "nothing is told"
;;

(* Whom a writer to [keeper] in [team] is told to ask: the Admin, the one
   Admin there with a linked account. *)
let keeper_givers =
  match Authz_types.Slack_user_id.of_string "U0ADMIN1" with
  | Ok account -> Slack_sender_access.Granters [ account ]
  | Error (_ : Authz_id.error) -> fail "U0ADMIN1 is no Slack user id"
;;

(* What a turned-away writer to [keeper] on the turn path is told for
   [decision]. [by_direct_message]: the writer wrote in a direct message, or
   the app's direct messages in the channel's workspace reach [keeper]. *)
let told ~by_direct_message decision =
  notice_of
    (Server_slack_sender_gate.verdict ~path:Server_slack_sender_gate.Turn
       ~asked:(fun () -> { Server_slack_sender_gate.givers = keeper_givers; by_direct_message })
       decision)
;;

let guest_name (rig : t) user_id =
  let engine_name = Result.get_ok (Authz_types.Engine_name.of_string keeper) in
  let team_id = Result.get_ok (Authz_types.Slack_team_id.of_string team) in
  let slack_user_id = Result.get_ok (Authz_types.Slack_user_id.of_string user_id) in
  let trusted = Result.get_ok (Authz_zone.read rig.fixture.zone) in
  let grant_id =
    Result.get_ok
      (Authz_slack_guest.admits trusted ~engine_name ~team_id ~slack_user_id)
  in
  Server_slack_guest_names.recall ~base_path:(Env_config_core.base_path ())
    { keeper_name = keeper; grant_id; sender_team_id = team; user_id }
;;
