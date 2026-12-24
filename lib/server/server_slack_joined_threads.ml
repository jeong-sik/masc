type admission_route =
  | Triggered_route
  | Ambient_route

let admission_route (item : Keeper_external_attention.item) =
  match
    List.filter (fun (name, _) -> String.equal name "route") item.Keeper_external_attention.metadata
  with
  | [ (_, "triggered") ] -> Ok Triggered_route
  | [ (_, "ambient") ] -> Ok Ambient_route
  | [] | _ :: _ -> Error "original Slack attention has no unique known admission route"

type thread = {
  registration : string option;
  channel_id : string;
  root_ts : string;
}

let admission_key = "slack_admission"

let admission_fields metadata =
  let open Result.Syntax in
  let invalid = Error "incomplete or invalid Slack message admission" in
  let read fields =
    let* () =
      Json_util.reject_unknown_fields ~surface:admission_key
        ~allowed:[ "app_team_id"; "sender_team_id"; "channel_type"; "is_app_mention"
                 ; "viewing_context"; "registration" ] fields
      |> Result.map_error (fun _ -> "ambiguous Slack message admission")
    in
    match List.assoc_opt "registration" fields with
    | None | Some `Null -> Ok (Some (fields, None))
    | Some (`String value) when Option.is_some (Authz_record.Hash.of_hex value) ->
      Ok (Some (fields, Some value))
    | Some _ -> invalid
  in
  match List.filter (fun (key, _) -> String.equal key admission_key) metadata with
  | [] -> Ok None
  | [ _, encoded ] ->
    (match Yojson.Safe.from_string encoded with
     | `Assoc fields -> read fields
     | _ | exception Yojson.Json_error _ -> invalid)
  | _ :: _ :: _ -> invalid

(* The thread a [triggered] Slack row put the Keeper in. Rows of other
   surfaces and ambient rows say nothing. *)
let joined_thread_of_item (item : Keeper_external_attention.item) =
  let thread channel_id root_ts =
    match admission_fields item.metadata with
    | Error _ -> None
    | Ok admission ->
      let registration = Option.bind admission snd in
      Some { channel_id; root_ts; registration }
  in
  match admission_route item, item.Keeper_external_attention.external_message with
  | ( Ok Triggered_route
    , Some
        { Keeper_external_attention.surface = Surface_ref.Slack { channel_id; _ }
        ; message_id
        ; reply_to_message_id
        } ) ->
    thread channel_id (Option.value reply_to_message_id ~default:message_id)
  | Ok Triggered_route,
    Some
      { Keeper_external_attention.surface =
          ( Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
          | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ )
      ; _
      }
  | Ok Ambient_route, (Some _ | None)
  | Error _, (Some _ | None) ->
    None
  | Ok Triggered_route, None -> (
    (* A reaction on the Keeper's message: the row names no message, and its
       surface names the thread the turn answers in. *)
    match item.conversation.surface with
    | Surface_ref.Slack { channel_id; thread_ts = Some root_ts; _ } ->
      thread channel_id root_ts
    | Surface_ref.Slack { thread_ts = None; _ }
    | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
    | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
      None)

module Thread_set = Set.Make (struct
  type t = thread

  let compare a b =
    match String.compare a.channel_id b.channel_id with
    | 0 ->
      (match String.compare a.root_ts b.root_ts with
       | 0 -> Option.compare String.compare a.registration b.registration
       | order -> order)
    | order -> order
end)

(* (base path, Keeper) -> threads, present only once the Keeper's log has been
   read in full. A row written while a read is in flight may be missed by it,
   so [remember_turn] holds it in [pending] until that read lands. With no read
   in flight and nothing loaded, the next read finds the row in the log. No
   I/O runs while [lock] is held. *)
let loaded : (string * string, Thread_set.t) Hashtbl.t = Hashtbl.create 16
let pending : (string * string, Thread_set.t) Hashtbl.t = Hashtbl.create 16
let reads_in_flight : (string * string, int) Hashtbl.t = Hashtbl.create 16
let lock = Mutex.create ()

let reads_of key = Option.value (Hashtbl.find_opt reads_in_flight key) ~default:0

(* Call with [lock] held. *)
let end_read key =
  match reads_of key - 1 with
  | 0 ->
    Hashtbl.remove reads_in_flight key;
    Hashtbl.remove pending key
  | left -> Hashtbl.replace reads_in_flight key left

let set_in table key = Option.value (Hashtbl.find_opt table key) ~default:Thread_set.empty

let read_log ~base_dir ~keeper_name =
  match Keeper_external_attention.load_events_result ~base_path:base_dir ~keeper_name with
  | Error error -> Error (Keeper_external_attention.read_error_to_string error)
  | Ok events ->
    Ok
      (List.fold_left
         (fun threads (Keeper_external_attention.Recorded item) ->
           match joined_thread_of_item item with
           | Some thread -> Thread_set.add thread threads
           | None -> threads)
         Thread_set.empty events)

let joined ~base_dir ~keeper_name thread =
  let key = (base_dir, keeper_name) in
  let known =
    Mutex.protect lock (fun () ->
      match Hashtbl.find_opt loaded key with
      | Some _ as threads -> threads
      | None ->
        Hashtbl.replace reads_in_flight key (reads_of key + 1);
        None)
  in
  match known with
  | Some threads -> Ok (Thread_set.mem thread threads)
  | None -> (
    match read_log ~base_dir ~keeper_name with
    | exception exn ->
      (* A cancelled read still ends, or [pending] would outlive it. *)
      Mutex.protect lock (fun () -> end_read key);
      raise exn
    | Error _ as error ->
      Mutex.protect lock (fun () -> end_read key);
      error
    | Ok from_log ->
      let threads =
        Mutex.protect lock (fun () ->
          (* Another reader may have loaded the Keeper meanwhile and rows may
             have been written since; the set only grows, so merge. *)
          let threads =
            Thread_set.union from_log (Thread_set.union (set_in pending key) (set_in loaded key))
          in
          Hashtbl.replace loaded key threads;
          end_read key;
          threads)
      in
      Ok (Thread_set.mem thread threads))

let remember_turn ~base_dir ~keeper_name thread =
  let key = (base_dir, keeper_name) in
  Mutex.protect lock (fun () ->
    match Hashtbl.find_opt loaded key, reads_of key with
    | Some threads, _ -> Hashtbl.replace loaded key (Thread_set.add thread threads)
    | None, 0 -> ()
    | None, _ -> Hashtbl.replace pending key (Thread_set.add thread (set_in pending key)))
