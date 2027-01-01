(* See slack_context_cache.mli. *)

module Key = struct
  type t =
    { keeper_name : string
    ; registration : string option
    ; team_id : string
    ; user_id : string
    }

  let compare a b =
    match String.compare a.keeper_name b.keeper_name with
    | 0 ->
      (match String.compare a.team_id b.team_id with
       | 0 ->
         (match String.compare a.user_id b.user_id with
          | 0 -> Option.compare String.compare a.registration b.registration
          | c -> c)
       | c -> c)
    | c -> c
end

module Key_map = Map.Make (Key)

type entry =
  { entities : Slack_gateway_state.app_context_entity list
  ; last_used_seq : int
  }

type t =
  { max_entries : int
  ; mu : Mutex.t
  ; mutable entries : entry Key_map.t
  ; sender_notices : (string * string * string, unit) Hashtbl.t
  ; sender_notice_order : (string * string * string) Queue.t
  ; mutable next_seq : int
  }

let create ~max_entries () =
  if max_entries <= 0 then
    invalid_arg "Slack_context_cache.create: max_entries must be positive";
  { max_entries
  ; mu = Mutex.create ()
  ; entries = Key_map.empty
  ; sender_notices = Hashtbl.create max_entries
  ; sender_notice_order = Queue.create ()
  ; next_seq = 0
  }

let max_entries t = t.max_entries

let with_mu t f = Mutex.protect t.mu f

let length t = with_mu t (fun () -> Key_map.cardinal t.entries)

let account_key ~registration ~keeper_name ~team_id ~user_id =
  match team_id with
  | Some team_id when String.trim team_id <> "" && String.trim user_id <> "" ->
    Some { Key.keeper_name; registration; team_id; user_id }
  | Some _ | None -> None

let evict_lru_one_locked t =
  let victim =
    Key_map.fold
      (fun key entry best ->
         match best with
         | None -> Some (key, entry.last_used_seq)
         | Some (best_key, best_seq) ->
           if entry.last_used_seq < best_seq
              || (entry.last_used_seq = best_seq && Key.compare key best_key < 0)
           then Some (key, entry.last_used_seq)
           else best)
      t.entries
      None
  in
  match victim with
  | Some (key, _) -> t.entries <- Key_map.remove key t.entries
  | None -> ()

let update ?registration t ~keeper_name ~team_id ~user_id entities =
  match account_key ~registration ~keeper_name ~team_id ~user_id with
  | None -> ()
  | Some key ->
    with_mu t (fun () ->
      match entities with
      | [] -> t.entries <- Key_map.remove key t.entries
      | _ :: _ ->
        if not (Key_map.mem key t.entries) then
          while Key_map.cardinal t.entries >= t.max_entries do
            evict_lru_one_locked t
          done;
        t.next_seq <- t.next_seq + 1;
        t.entries <-
          Key_map.add key { entities; last_used_seq = t.next_seq } t.entries)

let lookup ?registration t ~keeper_name ~team_id ~user_id =
  match account_key ~registration ~keeper_name ~team_id ~user_id with
  | None -> []
  | Some key ->
    with_mu t (fun () ->
      match Key_map.find_opt key t.entries with
      | None -> []
      | Some entry ->
        t.next_seq <- t.next_seq + 1;
        t.entries <-
          Key_map.add key { entry with last_used_seq = t.next_seq } t.entries;
        entry.entities)

let claim_sender_notice t ~keeper_name ~channel_id ~message_ts =
  let key = keeper_name, channel_id, message_ts in
  with_mu t (fun () ->
    if Hashtbl.mem t.sender_notices key then false
    else (
      if Queue.length t.sender_notice_order = t.max_entries then
        Hashtbl.remove t.sender_notices (Queue.take t.sender_notice_order);
      Hashtbl.add t.sender_notices key ();
      Queue.add key t.sender_notice_order;
      true))

let release_sender_notice t ~keeper_name ~channel_id ~message_ts =
  let key = keeper_name, channel_id, message_ts in
  with_mu t (fun () ->
    if Hashtbl.mem t.sender_notices key then (
      Hashtbl.remove t.sender_notices key;
      let order = t.sender_notice_order in
      for _ = 1 to Queue.length order do
        let queued = Queue.take order in
        if queued <> key then Queue.add queued order
      done))

let clear t =
  with_mu t (fun () ->
    t.entries <- Key_map.empty;
    Hashtbl.clear t.sender_notices;
    Queue.clear t.sender_notice_order)
