(** A package replacement after a lost reply. Only the worker is a
    fixture. The recipient grant, original route, current Keeper, dispatch
    checks and both journals belong to the server. *)
open Masc
open Alcotest
module Lab = Keeper_fork_lab
module S = Keeper_fork_store
module B = Lane_webhook_binding
module Inbox = Lane_webhook_ingress_store
module Call = Lane_addon_call_context
module Mcp = Mcp_protocol.Mcp_types

let ok = function Ok value -> value | Error why -> fail why
let bound result = ok (Result.map_error B.error_to_string result)
let saved result = ok (Result.map_error S.describe result)
let keeper = Lab.keeper
let installation = "studio"
let binding_id = "invitation"
let output = "line-7"
let write path bytes = Out_channel.with_open_bin path (fun out -> output_string out bytes)

let installation_key ~root ~installation_id ~binding_id bytes =
  let directory = List.fold_left (fun parent name ->
    let path = Filename.concat parent name in
    if not (Sys.file_exists path) then Unix.mkdir path 0o700;
    path) root ["secrets"; "lane-webhooks"; installation_id; binding_id] in
  let path = Filename.concat directory "signing" in
  write path bytes;
  Unix.chmod path 0o600;
  path
;;

let publish directory base_path version =
  let package = Filename.concat base_path version in
  Unix.mkdir package 0o700;
  let path = Filename.concat package "lane.toml" in
  write path (Printf.sprintf {|id=%S
revision="1"
title="Station"
image="fixture:1"
command=["server"]
contributions=["observe"]
[world.state]
mode="persistent"
[world.tools]
invocation="host_context"
callers="keeper"
replacement_check={read="radio_status",scope="channel",revision="queue_revision",tools=["radio_speak"]}
export=["radio_status","radio_speak","radio_inbox","radio_panel_reply"]
read_tools=["radio_status","radio_inbox"]
[resources]
cpus=0.5
memory_bytes=134217728
pids=16
max_reply_bytes=4194304
[world.outputs.%s]
all_lanes=true
|} installation output);
  write (Filename.concat directory "station.toml") (Printf.sprintf {|id=%S
run_id="run"
manifest_path=%S
operator_authority=true
[[webhooks]]
id=%S
direction="inbound"
identity={kind="installation"}
protocol="masc_v1"
output_id=%S
secret_name="signing"
fork={kind="radio_panel",guest=%S}
[binding]
sources=[]
|} installation path binding_id output keeper)
;;

let receive config (c : B.connection) delivery =
  let origin : Inbox.origin =
    { run_id=c.run_id; installation_id=c.installation_id; binding_id; output_id=output
    ; protocol=c.protocol; identity=c.identity; principal_fingerprint=c.principal_fingerprint
    ; configuration_revision=c.configuration_revision; authority_revision=c.authority_revision } in
  let body = Printf.sprintf
    {|{"delivery_id":%S,"payload":{"kind":"radio_panel_ask","channel":"fm"}}|} delivery in
  let row,_ = Inbox.admit ~config ~origin ~observed_at:(Unix.gettimeofday ())
      ~source:(Sender (Named delivery)) ~repeat:Same_bytes ~context:Plain ~handoff:Offer ~body
    |> Result.map_error Inbox.error_to_string |> ok in
  let principal_at_selection = bound (B.keeper_subject keeper) in
  ok (Inbox.drain ~config ~accept:(fun delivery ->
      Result.bind (Inbox.envelope delivery) (Inbox.grant_keeper ~config ~keeper ~principal_at_selection)));
  row.event_id
;;

let lose_reply (lab:Lab.t) event =
  let host = ok (Keeper_fork_access.capture ~base_path:lab.base_path ~keeper) in
  let source = Keeper_fork.Panel
      {installation; output; event; ask="ask"; channel_id="fm"; thread="thread"; revision="r1"} in
  let input = Keeper_fork_access.input host ~parent:event ~subject:"radio_panel_ask"
      ~context:"the original question" ~source in
  let db = lab.database in
  ignore (saved (S.submit db ~now:1. input));
  let row = Option.get (saved (S.claim db ~keeper ~trace:input.trace ~now:2.)) in
  let draft : Keeper_fork.draft =
    {text="answer";runtime=Lab.runtime_id;input_tokens=None;output_tokens=None} in
  let change row action = saved (S.change db ~now:3. row action) in
  let sending = change row (Begin_effect (draft, Authorized)) in
  let uncertain = change sending (Writer_exited "lost reply") in
  change uncertain (Acknowledge (Option.get (S.receipt uncertain)))
;;

let station ~before_dispatch calls (connection : Lane_addon_runtime.For_testing.connection) =
  (* A station enrols for directed delivery through its read-only status
     tool. An installation that merely exports an inbox is insufficient. *)
  let recipient = Yojson.Safe.from_string
    {|{"type":"object","properties":{"webhook_event_id":{"type":"string"}},"x-io.github.jeong-sik/masc.webhook-recipient":true}|} in
  let ordinary = `Assoc ["type",`String "object"] in
  let tool name schema = ok (Mcp.tool_of_yojson (`Assoc ["name",`String name; "inputSchema",schema])) in
  let tools = [tool "radio_status" ordinary; tool "radio_speak" ordinary;
               tool "radio_inbox" recipient; tool "radio_panel_reply" recipient] in
  { connection with exported_tools=(fun () -> tools);
    observation_effect=(function
      | "radio_status" | "radio_inbox" -> Call.Reads_only
      | _ -> Call.May_change);
    call_exported_tool=(fun ~on_result ~on_dispatch ~authorize ~principal ~model:_ ~name ~arguments ->
      let invoke = function
        | Some (Call.Checked_webhook_recipient {event_id;recheck}) ->
          let open Result.Syntax in
          before_dispatch ();
          let* () = recheck () |> Result.map_error (fun why -> Call.Host_refusal why) in
          let* () = on_dispatch () |> Result.map_error (fun why -> Call.Host_refusal why) in
          check bool "the original reader and event" true
            (principal=Call.Keeper keeper && name="radio_inbox"
             && arguments=`Assoc ["webhook_event_id", `String event_id]);
          calls := event_id :: !calls;
          let content = `Assoc ["installation", `String installation; "output", `String output;
            "webhook_event_id", `String event_id; "guest", `String keeper; "channel", `String "fm";
            "ask_id", `String "ask"; "thread_id", `String "thread"; "state", `String "withdrawn"] in
          let reply = {(Mcp.tool_result_of_text "closed") with structured_content=Some content} in
          on_result reply;
          Ok reply
        | Some (Controller _ | Webhook_recipient _) | None -> fail "missing checked delivery" in
      match authorize with
      | None -> fail "the station call lacks host mediation"
      | Some authorize ->
        authorize ~release_controller:(fun ~holder:_ ~reason:_ -> fail "no machine controller")
          ~snapshot:(fun () -> fail "no machine snapshot") ~invoke) }
;;

let replace ~worker_backend ~attach ~detach_all ~await () =
  Lab.with_runtime ~port:1 @@ fun ~sw lab env ->
  Masc_test_deps.with_server_eio_ready @@ fun () ->
  let config = lab.config and base_path = lab.base_path and clock = Eio.Stdenv.clock env in
  let root = Common.masc_dir_from_base_path ~base_path in
  let directory = Lane_addon_config.directory ~config_root:(Filename.concat root "config") in
  Fs_compat.mkdir_p directory;
  let secret = "station-fixture" in
  let key = installation_key ~root ~installation_id:installation ~binding_id secret in
  let calls = ref [] in
  let waiting = ref (fun () -> ()) in
  let before_dispatch () = !waiting () in
  Lane_addon_runtime.For_testing.reset ();
  Lane_addon_runtime.For_testing.with_backend (worker_backend (station ~before_dispatch calls)) @@ fun () ->
  let install version =
    publish directory base_path version;
    attach ~config ~directory installation;
    let resolve () = B.resolve_inbound ~config ~installation_id:installation ~binding_id in
    await clock (fun () -> Result.is_ok (resolve ()));
    await clock (fun () -> List.mem "radio_inbox" (Lane_addon_exports.exported_tool_names ~config));
    let c = B.inbound_connection (bound (resolve ())) in
    let route : Lane_addon_tool_export.webhook_route =
      {webhook_run=c.run_id;webhook_installation=installation;webhook_package=installation} in
    (match Lane_addon_exports.webhook_availability ~config ~access:(Keeper keeper) ~route
             ~reserved:(Unified_tool_registry.reserved_tool_names ()) with
     | Serving _ -> c
     | Replaced -> fail "a different station owns the run"
     | Unavailable -> fail "station has no directed tools for this recipient") in
  Eio.Time.with_timeout_exn clock 15. @@ fun () ->
  Fun.protect ~finally:(fun () -> detach_all ~clock ~config ~directory) @@ fun () ->
  let before = install "first-package" in
  let event = receive config before "question" in
  let held = lose_reply lab event in
  check bool "the uncertain reply holds the conversation" true (S.held held);
  let panel = Server_keeper_fork_radio.panel ~sw ~config in
  let pending =
    let event = receive config before "next" in
    let host = ok (Keeper_fork_access.capture ~base_path ~keeper) in
    let input = Keeper_fork_access.input host ~parent:event ~subject:"radio_panel_ask"
        ~context:event ~source:(Panel_delivery {installation;output;event}) in
    match saved (S.submit lab.database ~now:3. input) with
    | Created row -> row
    | Existing _ -> fail "two distinct invitations shared a ticket" in
  let refused row = match panel.capture row with
    | Refusal why -> why
    | Not_available -> fail "the original station should still be available"
    | Question _ -> fail "a revoked invitation reached the question" in
  (* The worker was busy. Its turn comes after the operator rotated the
     signing key, even though the initial check found the original key. *)
  let reached = ref false in
  waiting := (fun () -> reached := true; write key "replacement");
  let refusal = refused pending in
  if not !reached then failf "invitation never reached the worker queue (%s)" refusal;
  check (list string) "the new key stopped the read before dispatch" [] !calls;
  waiting := (fun () -> ());
  write key secret;
  detach_all ~clock ~config ~directory;
  let after = install "second-package" in
  check bool "changing only the manifest path changes the authority" true
    (before.authority_revision <> after.authority_revision);
  check bool "the new package cannot prepare an answer for an earlier receipt" true
    (B.retained_fork ~config ~installation_id:installation ~binding_id
       ~output_id:output ~authority_revision:before.authority_revision = Error B.Authority_changed);
  ignore (refused pending);
  let evidence = match panel.observe held with
    | Some value -> value
    | None -> failf "no closure from the replacement station after %d reads" (List.length !calls) in
  let closed = saved (S.change lab.database ~now:4. held (Destination_closed evidence)) in
  check bool "the original outcome is unchanged and its hold is gone" true
    (not (S.held closed) && S.receipt held = S.receipt closed && held.phase = closed.phase);
  check (list string) "read exactly the original invitation" [event] !calls
;;
