(* See slack_context_cache.mli. *)

module Key = struct
  type t =
    { keeper_name : string
    ; team_id : string option
    ; user_id : string option
    }

  let compare a b =
    match String.compare a.keeper_name b.keeper_name with
    | 0 ->
      (match Option.compare String.compare a.team_id b.team_id with
       | 0 -> Option.compare String.compare a.user_id b.user_id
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
  ; mutable next_seq : int
  }

let default_max_entries = 1024

let create ?(max_entries = default_max_entries) () =
  if max_entries <= 0 then
    invalid_arg "Slack_context_cache.create: max_entries must be positive";
  { max_entries
  ; mu = Mutex.create ()
  ; entries = Key_map.empty
  ; next_seq = 0
  }

let max_entries t = t.max_entries

let with_mu t f = Mutex.protect t.mu f

let length t = with_mu t (fun () -> Key_map.cardinal t.entries)

let non_empty_opt = function
  | None -> None
  | Some value ->
    let trimmed = String.trim value in
    if String.equal trimmed "" then None else Some trimmed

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

let update t ~keeper_name ~team_id ?user_id entities =
  let key =
    { Key.keeper_name
    ; team_id = non_empty_opt team_id
    ; user_id = non_empty_opt user_id
    }
  in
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

let touch_and_read_locked t key =
  match Key_map.find_opt key t.entries with
  | None -> None
  | Some entry ->
    t.next_seq <- t.next_seq + 1;
    t.entries <-
      Key_map.add key { entry with last_used_seq = t.next_seq } t.entries;
    Some entry.entities

let lookup t ~keeper_name ~team_id ~user_id =
  let team_id = non_empty_opt team_id in
  let user_id = non_empty_opt (Some user_id) in
  with_mu t (fun () ->
    let exact =
      match user_id with
      | Some _ -> touch_and_read_locked t { Key.keeper_name; team_id; user_id }
      | None -> None
    in
    match exact with
    | Some entities -> entities
    | None ->
      (match touch_and_read_locked t { Key.keeper_name; team_id; user_id = None } with
       | Some entities -> entities
       | None -> []))

let clear t =
  with_mu t (fun () ->
    t.entries <- Key_map.empty)
