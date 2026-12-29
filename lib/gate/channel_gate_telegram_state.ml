module Store=Channel_gate_binding_store
module Api=Telegram_rest_client
let connector_id="telegram"
let display_name="Telegram"
let channel="telegram"
let binding_store_path = Env_config_telegram.binding_store_path
let binding_audit_path = Env_config_telegram.binding_audit_path
let store=Store.create ~connector_id ~binding_store_path ~binding_store_read_path:binding_store_path
  ~binding_audit_path ~binding_audit_read_path:binding_audit_path ~guild_id_field:Store.Include_empty
open Result.Syntax

type poll_state = Not_configured | Starting | Polling of {bot_user_id:int64;next_offset:int64 option} | Degraded of string
let state=Atomic.make Starting

type delivery_delay =
  { retry_at : float
  ; retry_after : int
  ; sent_messages : (int64 * int) list
  ; remaining_parts : int
  }

(* Live delays belong to the original delivery fiber. Share only counts
   and the first due time, without exposing chat ids or pending bodies. *)
let delayed : (int, delivery_delay) Hashtbl.t = Hashtbl.create 4
let delayed_lock = Mutex.create ()
let wait_id = Atomic.make 0

let delivery_status () =
  let count, sent, remaining, next =
    Mutex.protect delayed_lock (fun () ->
      Hashtbl.fold (fun _ delay (count, sent, remaining, next) ->
        count + 1, sent + List.length delay.sent_messages, remaining + delay.remaining_parts,
        Some (Option.fold ~none:delay.retry_at ~some:(Float.min delay.retry_at) next))
        delayed (0, 0, 0, None))
  in
  `Assoc
    [ "waiting", `Int count
    ; "confirmed_parts", `Int sent
    ; "remaining_parts", `Int remaining
    ; "next_retry_at", Option.fold ~none:`Null ~some:(fun at -> `Float at) next
    ]
;;

let await_retry ~clock ~on_delayed delay =
  let id = Atomic.fetch_and_add wait_id 1 in
  Mutex.protect delayed_lock (fun () -> Hashtbl.add delayed id delay);
  Fun.protect
    ~finally:(fun () ->
      Mutex.protect delayed_lock (fun () -> Hashtbl.remove delayed id);
      Gate_connector_announce.changed ~connector_id)
    (fun () ->
      Gate_connector_announce.changed ~connector_id;
      on_delayed delay;
      Eio.Time.sleep_until clock delay.retry_at)
;;


(* What the connector list draws from the poll state: whether it polls, as
   which bot, and why not. The offset moves with every poll and is not drawn,
   so only a change of the rest tells readers (RFC-0480 §3.4). *)
let same_drawn_state previous next =
  match previous, next with
  | Not_configured, Not_configured | Starting, Starting -> true
  | Polling previous, Polling next -> Int64.equal previous.bot_user_id next.bot_user_id
  | Degraded previous, Degraded next -> String.equal previous next
  | (Not_configured | Starting | Polling _ | Degraded _),
    (Not_configured | Starting | Polling _ | Degraded _) -> false

let publish next =
  let previous = Atomic.exchange state next in
  if not (same_drawn_state previous next) then Gate_connector_announce.changed ~connector_id

let record_not_configured () = publish Not_configured
let record_starting () = publish Starting
let record_error detail = publish (Degraded detail)
let record_poll_ok ~bot_user_id ~next_offset = publish (Polling {bot_user_id;next_offset})
let current_bot_user_id () =
  match Atomic.get state with
  | Polling {bot_user_id; _} -> Some bot_user_id
  | Not_configured | Starting | Degraded _ -> None

let connected () =
  Env_config_telegram.is_enabled ()
  && match Atomic.get state with Polling _ -> true | Not_configured | Starting | Degraded _ -> false
let credential_source_of :
    Env_config_telegram.credential_source -> Channel_gate_connector.credential_source =
  function
  | `File -> Credential_file
  | `Env -> Credential_env
  | `None -> Credential_none

let read ?(audit_limit = 10) () : Channel_gate_connector.snapshot * Channel_gate_connector.rows =
  let binding_read =
    Store.read_bindings_result store
    |> Result.map_error Store.binding_store_error_to_string
  in
  let setting = Env_config_telegram.connector_state () in
  let config_state = Channel_gate_connector.config_state_of_switch setting in
  let enabled = setting = Env_config_telegram.Enabled in
  let credential_source = Env_config_telegram.credential_source () in
  let configured = Option.is_some (Env_config_telegram.bot_token_opt ()) in
  let available = enabled && configured && Result.is_ok binding_read in
  let current = Atomic.get state in
  let connected =
    match current with
    | Polling _ -> available
    | Not_configured | Starting | Degraded _ -> false
  in
  let poll_error =
    match setting with
    | Env_config_telegram.Disabled -> ""
    | Env_config_telegram.Invalid_configuration detail -> detail
    | Env_config_telegram.Enabled ->
      (match current with
       | Degraded detail -> detail
       | Not_configured -> "TELEGRAM_BOT_TOKEN is not configured"
       | Starting | Polling _ -> "")
  in
  let binding_error =
    match binding_read with Ok _ -> None | Error error -> Some error
  in
  let error =
    [ (if String.equal poll_error "" then None else Some poll_error)
    ; binding_error
    ]
    |> List.filter_map Fun.id
    |> String.concat "; "
  in
  (* bot_user_id goes out as a string, as every connector sends it: the
     dashboard and TUI read one string field for all connectors. *)
  let bot_user_id, next_offset =
    match current with
    | Polling { bot_user_id; next_offset } ->
        `String (Int64.to_string bot_user_id),
        Option.fold ~none:`Null
          ~some:(fun n -> `Intlit (Int64.to_string n)) next_offset
    | Not_configured | Starting | Degraded _ -> `Null, `Null
  in
  ( { available
  ; connected
  ; stale = false
  ; error
  ; updated_at = Gate_time_util.iso8601_of_unix (Unix.gettimeofday ())
  ; bot_token_present = Some configured
  ; credential_source = Some (credential_source_of credential_source)
  ; imessage = None
  ; imessage_config = None
  ; runtime = Channel_gate_connector.Polling config_state
  ; details =
      [ "status_source", `String "in_process_gateway"
      ; "bot_user_id", bot_user_id
      ; "next_offset", next_offset
      ; "delivery_delay", delivery_status ()
      ]
  }
  , { binding_read
    ; target_rows = Channel_gate_connector.Channel_rows
    ; binding_store_path = binding_store_path ()
    ; audit_path = binding_audit_path ()
    ; recent_audit = Store.read_recent_audit store ~limit:audit_limit
    } )

let snapshot () = fst (read ())

let status_json () =
  let snapshot, rows = read () in
  Channel_gate_connector.snapshot_status_json ~channel ~rows snapshot

let resolve_keeper_for_channel_result ~channel_id =
  Result.map (fun bindings -> Option.map (fun (binding:Store.binding) -> binding.keeper_name)
    (Store.find_binding_by_channel_id bindings ~channel_id)) (Store.read_bindings_result store)
let bound_channels ~keeper_name = Store.bound_channels_result store ~keeper_name

(* The chat ID as Telegram writes it. The row is found by its text, so a
   second spelling of the same number would be a second row. *)
let canonical_chat_id channel_id =
  let channel_id=String.trim channel_id in
  let refuse detail=Error (Store.Mutation_refused (Store.Invalid_binding detail)) in
  match Int64.of_string_opt channel_id with
  | None -> refuse "Telegram binding requires a numeric chat ID"
  | Some id when id=0L || Int64.to_string id<>channel_id ->
    refuse "Telegram binding requires the canonical numeric chat ID"
  | Some _ -> Ok channel_id
let bind_if ~still ~channel_id ~keeper_name ~actor_name =
  let* channel_id=canonical_chat_id channel_id in
  Store.bind ~still store ~channel_id ~keeper_name ~actor_name
let bind ~channel_id ~keeper_name ~actor_name =
  let* channel_id=canonical_chat_id channel_id in
  Store.bind store ~channel_id ~keeper_name ~actor_name |> Result.map(fun ()->status_json ())
let unbind_owned ?expected_keeper_name ~channel_id ~actor_name () =
  let* channel_id=canonical_chat_id channel_id in
  Store.unbind store ?expected_keeper_name ~channel_id ~actor_name ()
  |> Result.map(fun ()->status_json ())
let unbind ~channel_id ~actor_name = unbind_owned ~channel_id ~actor_name ()
let unbind_if_keeper ~channel_id ~expected_keeper_name ~actor_name =
  unbind_owned ~expected_keeper_name ~channel_id ~actor_name ()

(* The documented 4096-character sendMessage boundary. Count UTF-16 units
   conservatively so astral scalars never overrun either character convention;
   all original UTF-8 bytes and ordering are preserved. *)
let chunks text =
  let rec scan start index units acc =
    if index=String.length text then Ok(List.rev(if index=start then acc else String.sub text start (index-start)::acc))
    else
      let decoded=String.get_utf_8_uchar text index in
      if not(Uchar.utf_decode_is_valid decoded) then Error(Api.Invalid_request "reply UTF-8")
      else
        let bytes=Uchar.utf_decode_length decoded in
        let width=if Uchar.to_int(Uchar.utf_decode_uchar decoded)>0xffff then 2 else 1 in
        if units+width>4096 then scan index index 0 (String.sub text start (index-start)::acc)
        else scan start (index+bytes) (units+width) acc in
  scan 0 0 0 []
type send_error = Api_failure of Api.error | Partial_delivery of {sent_messages:(int64 * int) list;cause:Api.error}
let pp_send_error fmt = function
  | Api_failure error -> Api.pp_error fmt error
  | Partial_delivery {sent_messages;cause} ->
    Format.fprintf fmt "telegram partial delivery [%s]: %a"
      (String.concat "," (List.map(fun (chat,id)->Printf.sprintf "%Ld/%d" chat id) sent_messages)) Api.pp_error cause
(* Only an explicit flood refusal identifies a message that was not
   applied. A transport failure, a bare 429, or conflicting migration
   coordinates must never lead to a second send. *)
let flood_delay = function
  | Api.Api_error { status = 429; code = 429; retry_after = Some seconds; migrate_to_chat_id = None } ->
    Some seconds
  | Api.Api_error _ | Invalid_request _ | Invalid_response _ | Transport_failed | Http_status _ ->
    None
;;

let send_message ?post ~clock ~bot_user_id ~chat_id ~message_thread_id
    ~direct_messages_topic_id ~reply_to_message_id ~html ~messages
    ~check_resume ?(on_delayed = ignore) ?(on_posted = ignore) () =
  let failed sent cause =
    Error (match sent with
      | [] -> Api_failure cause
      | _ :: _ -> Partial_delivery {sent_messages = List.rev sent; cause})
  in
  let client () =
    let* token =
      match Env_config_telegram.bot_token_opt () with
      | Some token -> Ok token
      | None -> Error (Api.Invalid_request "TELEGRAM_BOT_TOKEN missing")
    in
    let* client = Api.create ~token in
    let* actual = Api.get_me ?post ~clock client () in
    if actual.is_bot && actual.id = bot_user_id then Ok client
    else Error (Api.Invalid_request "configured bot differs from continuation")
  in
  let rec connect ~resumed sent parts =
    match client () with
    | Ok verified ->
      (* getMe itself can suspend. Confirm the attachment to the original
         Keeper after that read, right before resuming the refused part. *)
      (match if resumed then check_resume () else Ok () with
       | Ok () -> send verified sent parts
       | Error reason -> failed sent (Api.Invalid_request reason))
    | Error cause -> rejected sent parts cause
  and rejected sent parts cause =
    match flood_delay cause with
    | None -> failed sent cause
    | Some retry_after ->
      (* The provider's unit is one second. A repeated zero must yield the
         fiber and cannot spin on the network. Nothing holds a store lock. *)
      let retry_at = Eio.Time.now clock +. float_of_int (max 1 retry_after) in
      let delay =
        { retry_at; retry_after; sent_messages = List.rev sent; remaining_parts = List.length parts }
      in
      await_retry ~clock ~on_delayed delay;
      Eio.Fiber.check ();
      (match check_resume () with
       | Ok () -> connect ~resumed:true sent parts
       | Error reason -> failed sent (Api.Invalid_request reason))
  and send verified sent = function
    | [] -> Ok ()
    | (text :: rest as parts) ->
      match Api.send_message ?post ~clock verified ~chat_id ?message_thread_id
              ?direct_messages_topic_id ?reply_to_message_id ~html ~text () with
      | Error cause -> rejected sent parts cause
      | Ok delivered ->
        let sent = (delivered.chat_id, delivered.message_id) :: sent in
        if delivered.chat_id <> chat_id || delivered.message_thread_id <> message_thread_id
           || delivered.direct_messages_topic_id <> direct_messages_topic_id
           || delivered.message_id <= 0
        then failed sent (Api.Invalid_response "reply destination/message identity differs from continuation")
        else (on_posted text; send verified sent rest)
  in
  if messages = [] || List.exists (String.equal "") messages
  then failed [] (Api.Invalid_request "empty reply")
  else connect ~resumed:false [] messages
;;
