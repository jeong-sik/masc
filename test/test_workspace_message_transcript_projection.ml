open Alcotest
open Masc
module Chat = Masc.Keeper_chat_store
module Projection = Server_bootstrap_loops.For_testing

let rec remove_tree path =
  if Sys.is_directory path then (
    Sys.readdir path |> Array.iter (fun name -> remove_tree (Filename.concat path name));
    Unix.rmdir path)
  else Sys.remove path

(* The server enables the guard before any delivery runs. With the guard off,
   [Eio_guard.with_mutex] runs its body without a lock, so a store call made
   from a system thread passes here and raises [Non_eio_mutex_context] there. *)
let with_workspace run = Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  let base_dir = Filename.temp_file "workspace-message-projection-" "" in
  Sys.remove base_dir; Unix.mkdir base_dir 0o700;
  Fun.protect ~finally:(fun () -> Eio_guard.disable (); remove_tree base_dir) (fun () ->
    let config = Workspace_utils.default_config_uncached base_dir in
    Fs_compat.mkdir_p (Workspace_utils.masc_dir config);
    run config)

let accepted = function Ok value -> value | Error detail -> fail detail
let accepted_rows = function
  | Ok value -> value
  | Error error -> fail (Chat.strict_decode_error_to_string error)
let delivery content : Workspace_broadcast.broadcast_delivery =
  { request_id = "wmsg-0123456789abcdef0123456789abcdef"; seq=1
  ; rendered=content; from_agent="verifier"; sender_origin=None; content; mention=None
  ; routing=Masc_domain.Resolve_mentions []
  ; workspace_only=false
  ; msg_type="broadcast"; mention_delivery=Passive
  ; fanout_state=Fanout_durable_admitted; audience=Fleet_conversation }

let rows config = Chat.load_all_result ~base_dir:config.Workspace_utils.base_path
  ~keeper_name:"beta" |> accepted_rows
let project config sender_authority message =
  Projection.append_workspace_message_to_recipient ~base_path:config.Workspace_utils.base_path
    ~sender_authority message ~keeper_name:"beta" |> accepted

let test_passive sender_authority () = with_workspace @@ fun config ->
  let content = "Goal title: @beta\nEvidence quotes @beta without requesting work." in
  let message = delivery content in
  project config sender_authority message;
  project config sender_authority message;
  let messages = rows config in
  check int "one transcript row across retry" 1 (List.length messages);
  let row = List.hd messages in
  check string "literal evidence is preserved" content row.Chat.content;
  check int "passive projection cannot create mention metadata" 0 (List.length row.mentions);
  check bool "broadcast context keeps its typed surface" true (row.surface=Some Surface_ref.Broadcast);
  let raw = Fs_compat.load_file (Chat.chat_path ~base_dir:config.base_path ~keeper_name:"beta") in
  let json = Yojson.Safe.from_string (String.trim raw) in
  check bool "empty mentions are explicitly durable" true
    (Yojson.Safe.Util.member "mentions" json = `List [])

let test_active_mention_survives_projection () = with_workspace @@ fun config ->
  let message = delivery "@beta please review this Goal" in
  let request = Keeper_chat_delivery_identity.Request_id.of_string message.request_id |> accepted in
  let speaker : Chat.speaker =
    {speaker_id=Some "verifier";speaker_name=Some "verifier";speaker_authority=External} in
  ignore (Chat.append_user_message_once ~base_dir:config.base_path ~keeper_name:"beta"
    ~delivery_key:(Keeper_chat_delivery_identity.Workspace_message request)
    ~content:message.content ~surface:Surface_ref.Broadcast ~speaker () |> accepted);
  let before = rows config in
  check bool "ordinary inbound mentions are still parsed" true
    ((List.hd before).Chat.mentions <> []);
  project config Lane_addon_broadcast_delivery.External_sender message;
  check bool "existing mention authority survives the passive fleet pass" true (rows config=before)

let () = run "Workspace message transcript projection"
  ["transcript", [
    test_case "external notification is passive" `Quick
      (test_passive Lane_addon_broadcast_delivery.External_sender);
    test_case "Keeper fleet context is passive" `Quick
      (test_passive Lane_addon_broadcast_delivery.Keeper_sender);
    test_case "active mention survives passive projection" `Quick test_active_mention_survives_projection]]
