(* See the interface. *)

module Line = Keeper_slack_guest_inbox_line
module Conversation = Keeper_slack_guest_conversation
module Inbox = Keeper_slack_guest_inbox
module Walk = Keeper_slack_guest_walk
module Message = Server_slack_guest_message

let ( let* ) = Result.bind

type t =
  { sw : Eio.Switch.t
  ; base_path : string
  ; config_dir : string option
  ; run_id : Line.Run_id.t
  ; slots : Eio.Semaphore.t
  ; deps : Message.deps
  ; opened : (string, Inbox.t) Hashtbl.t  (** Read and written under [opening] only. *)
  ; opening : Eio.Mutex.t
  }

let create ~sw ~base_path ~config_dir ~run_id ~max_concurrent_walks deps =
  { sw
  ; base_path
  ; config_dir
  ; run_id
  ; slots = Eio.Semaphore.make max_concurrent_walks
  ; deps
  ; opened = Hashtbl.create 8
  ; opening = Eio.Mutex.create ()
  }
;;

(* ---------------------------------------------------------------- *)
(* Drains                                                           *)
(* ---------------------------------------------------------------- *)

(* A drain is a fiber of the server's switch: an exception it lets out would
   fail that switch. *)
let guarded ~engine_name f =
  match f () with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.error
      ~keeper_name:engine_name
      "slack guest drain stopped keeper=%s: %s"
      engine_name
      (Printexc.to_string exn)
;;

let with_slot t f =
  Eio.Semaphore.acquire t.slots;
  Fun.protect ~finally:(fun () -> Eio.Semaphore.release t.slots) f
;;

(* The message already has its exit row when [process] raises, so the
   exception ends the message, not the drain: the conversation's next
   message, claimable now, is still taken. *)
let processed t inbox ~engine_name (claimed : Inbox.claimed) =
  match Message.process t.deps ~base_path:t.base_path inbox ~engine_name claimed with
  | () -> ()
  | exception (Eio.Cancel.Cancelled _ as cancelled) -> raise cancelled
  | exception exn ->
    Log.Keeper.error
      ~keeper_name:engine_name
      "slack guest message raised keeper=%s event=%s: %s"
      engine_name
      (Line.Event_id.to_string claimed.received.event_id)
      (Printexc.to_string exn)
;;

(* Claims under a slot until nothing is left to claim. Each claim also forks
   a sibling drain, which waits for a free slot and takes another
   conversation's message, so free slots fill without a wake per message. A
   conversation's next message is claimable only once the one before is
   closed, so siblings never hold one conversation together. *)
let rec drain t inbox ~engine_name =
  let claimed_one =
    with_slot t (fun () ->
      match Inbox.claim_next inbox t.run_id with
      | Error error ->
        Log.Keeper.error
          ~keeper_name:engine_name
          "slack guest claim failed keeper=%s: %s"
          engine_name
          (Inbox.error_to_string error);
        false
      | Ok None -> false
      | Ok (Some claimed) ->
        Eio.Fiber.fork ~sw:t.sw (fun () ->
          guarded ~engine_name (fun () -> drain t inbox ~engine_name));
        processed t inbox ~engine_name claimed;
        true)
  in
  if claimed_one then drain t inbox ~engine_name
;;

let sweep t ~engine_name =
  match Walk.sweep_leftovers ~base_path:t.base_path ~keeper_name:engine_name ~config_dir:t.config_dir with
  | Ok () -> ()
  | Error (first, rest) ->
    List.iter
      (fun error ->
         Log.Keeper.warn
           ~keeper_name:engine_name
           "slack guest walk leftovers not removed keeper=%s: %s"
           engine_name
           (Walk.sweep_error_to_string error))
      (first :: rest)
;;

(* The inbox of [engine_name], started for this run the first time: what
   stopped walks left is removed before any walk of the Keeper runs here,
   and [on_start] runs once, before the run's first claim. Only a started
   inbox is kept, after every step that can fail, so the lock is never left
   over a half-made entry. *)
let open_inbox t ~engine_name =
  Eio.Mutex.use_ro t.opening (fun () ->
    match Hashtbl.find_opt t.opened engine_name with
    | Some inbox -> Ok (inbox, [])
    | None ->
      sweep t ~engine_name;
      let* inbox =
        Inbox.load ~base_path:t.base_path ~engine_name |> Result.map_error Inbox.error_to_string
      in
      let* plan = Inbox.on_start inbox t.run_id |> Result.map_error Inbox.error_to_string in
      Log.Keeper.info
        ~keeper_name:engine_name
        "slack guest inbox started keeper=%s run=%s rerunnable=%d notified=%d closed_silently=%d"
        engine_name
        (Line.Run_id.to_string t.run_id)
        (List.length plan.rerunnable)
        (List.length plan.notify)
        (List.length plan.closed_silently);
      Hashtbl.replace t.opened engine_name inbox;
      Ok (inbox, plan.notify))
;;

let wake t ~engine_name =
  Eio.Fiber.fork ~sw:t.sw (fun () ->
    (* The gateway waits on this call to ACK Slack: let it go on first. *)
    Eio.Fiber.yield ();
    guarded ~engine_name (fun () ->
      match open_inbox t ~engine_name with
      | Error detail ->
        Log.Keeper.error
          ~keeper_name:engine_name
          "slack guest inbox not started keeper=%s: %s"
          engine_name
          detail
      | Ok (inbox, notify) ->
        (* [tell] logs what it could not send, so each guest is told in
           turn and the drain still runs. *)
        List.iter
          (fun received ->
             Message.tell t.deps ~engine_name received Server_slack_guest_notice.Cannot_answer)
          notify;
        drain t inbox ~engine_name))
;;

(* By [lstat]: a link is no directory here. A missing path is none. *)
let directory_here path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR; _ } -> Ok true
  | { Unix.st_kind = Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Ok false
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code))
;;

type guest_folders =
  { with_guests : string list
  ; unreadable : (string * string) list
  }

(* A Keeper's runtime folder is a directory. The files beside them, such
   as [<keeper>.json] and [<keeper>.decisions.jsonl], name no Keeper
   folder, so no guest folder is looked for under them. *)
let guest_folder ~base_path ~keepers_dir engine_name =
  let* keeper_folder = directory_here (Filename.concat keepers_dir engine_name) in
  if keeper_folder
  then directory_here (Conversation.guests_dir ~base_path ~engine_name)
  else Ok false
;;

let guest_folders ~base_path =
  let keepers_dir = Common.keepers_runtime_dir_of_base ~base_path in
  let* present = directory_here keepers_dir in
  if not present
  then Ok { with_guests = []; unreadable = [] }
  else (
    match Sys.readdir keepers_dir with
    | exception Sys_error detail -> Error detail
    | names ->
      let with_guests, unreadable =
        Array.to_list names
        |> List.sort String.compare
        |> List.fold_left
             (fun (with_guests, unreadable) engine_name ->
                match guest_folder ~base_path ~keepers_dir engine_name with
                | Ok true -> engine_name :: with_guests, unreadable
                | Ok false -> with_guests, unreadable
                | Error detail -> with_guests, (engine_name, detail) :: unreadable)
             ([], [])
      in
      Ok { with_guests = List.rev with_guests; unreadable = List.rev unreadable })
;;

(* A Keeper whose folder cannot be read is logged and left out; the others
   are still woken. *)
let wake_existing t =
  match guest_folders ~base_path:t.base_path with
  | Error detail -> Log.Keeper.error "slack guest inboxes not listed: %s" detail
  | Ok { with_guests; unreadable } ->
    List.iter
      (fun (engine_name, detail) ->
         Log.Keeper.error ~keeper_name:engine_name "slack guest folder not read keeper=%s: %s"
           engine_name detail)
      unreadable;
    List.iter (fun engine_name -> wake t ~engine_name) with_guests
;;

(* ---------------------------------------------------------------- *)
(* The server's runner                                              *)
(* ---------------------------------------------------------------- *)

let start ~sw ~env ~state =
  let config = Mcp_server.workspace_config state in
  let base_path = config.Workspace.base_path in
  let config_dir = Env_config_core.masc_config_dir_opt () in
  let clock = Eio.Stdenv.clock env in
  let deps =
    { Message.recheck = Server_slack_guest_host.recheck
    ; patch_walk =
        Server_slack_guest_patch_walk.find
          ~ground:(fun () -> Patchbay_walk_host.live_ground ~config)
          ~config
    ; resolve_host = Server_slack_guest_host.resolve_host ~state
    ; walk =
        (fun ~host ~key ~guest ~walk_id ->
          let { Walk.result; stopped_at; cleanup } =
            Walk.run
              ~base_path
              ~config_dir
              ~host:host.Message.host
              ~runtime_id:host.runtime_id
              ~persona:host.persona
              ~key
              ~guest
              ~walk_id
          in
          { Message.answer = Result.map (fun (answer : Walk.answer) -> (answer :> string)) result
          ; stopped_at
          ; cleanup
          })
    ; send =
        (fun ~authorize ~keeper_name ~channel_id ~thread_ts ~text ->
          Server_slack_in_process_gateway.send_reply ~authorize ~keeper_name ~clock ~channel_id ~thread_ts
            ~text
          |> Result.map_error Server_slack_in_process_gateway.reply_failure_to_string)
    ; send_ephemeral =
        (fun ~authorize ~keeper_name ~channel_id ~user_id ~thread_ts ~text ->
          Server_slack_in_process_gateway.send_ephemeral
            ~authorize
            ~keeper_name
            ~clock
            ~channel_id
            ~user_id
            ~thread_ts
            ~text
          |> Result.map_error Server_slack_in_process_gateway.reply_failure_to_string)
    }
  in
  let t =
    create
      ~sw
      ~base_path
      ~config_dir
      ~run_id:(Line.Run_id.fresh ())
      ~max_concurrent_walks:(Env_config_keeper.KeeperSlackGuests.max_concurrent_walks ())
      deps
  in
  Atomic.set
    Server_slack_in_process_gateway.guest_runner
    (Server_slack_in_process_gateway.Running (fun ~engine_name -> wake t ~engine_name));
  Eio.Switch.on_release sw (fun () ->
    Atomic.set Server_slack_in_process_gateway.guest_runner Server_slack_in_process_gateway.Not_running);
  wake_existing t
;;
