open Board_types

module Ids = Set_util.StringSet

type t = { posts : Ids.t; comments : Ids.t }

let expired (store : store) ~now =
  let limit = Limits.sweeper_batch_size in
  let due expiry = Float.compare expiry 0.0 > 0 && Float.compare expiry now < 0 in
  let chosen = ref 0 in
  let parents =
    Hashtbl.fold (fun id (post : post) acc ->
      if !chosen < limit && due post.expires_at then (
        incr chosen;
        id :: acc)
      else acc)
      store.posts []
  in
  (* The primary table owns membership. A single expired thread needs
     only an equality check. Index the parents once when they compete for
     the same reply budget. *)
  let counters = List.map (fun id -> id, ref 0) parents in
  let find_parent =
    match counters with
    | [] -> (fun _ -> None)
    | [id, count] ->
      let found = Some count in
      (fun key -> if String.equal key id then found else None)
    | _ :: _ :: _ ->
      let index = Hashtbl.create !chosen in
      List.iter (fun (id, count) -> Hashtbl.add index id (Some count)) counters;
      (fun key -> try Hashtbl.find index key with Not_found -> None)
  in
  if !chosen > 0 then
    Hashtbl.iter (fun _ (comment : comment) ->
      match find_parent (Post_id.to_string comment.post_id) with
      | Some count -> incr count
      | None -> ())
      store.comments;
  (* Reserve the shared reply budget in the same parent order as the
     sweep. A childless post can still expire after the budget is spent. *)
  let free = ref limit in
  let posts =
    List.fold_left (fun done_ids (id, count) ->
      let complete = !count <= !free in
      count := min !count !free;
      free := !free - !count;
      if complete then Ids.add id done_ids else done_ids)
      Ids.empty counters
  in
  let take_if_room allowance id acc =
    if !allowance = 0 then acc
    else (
      decr allowance;
      Ids.add id acc)
  in
  let comments =
    let ordinary id (comment : comment) acc =
      if due comment.expires_at then take_if_room free id acc else acc
    in
    if !chosen = 0 then Hashtbl.fold ordinary store.comments Ids.empty
    else
      Hashtbl.fold (fun id (comment : comment) acc ->
        match find_parent (Post_id.to_string comment.post_id) with
        | Some reserved -> take_if_room reserved id acc
        | None -> ordinary id comment acc)
        store.comments Ids.empty
  in
  { posts; comments }

let may_have_expired (store : store) ~now =
  match store.next_expiry with
  | Expiry_unscanned -> true
  | Expires_no_earlier_than at -> Float.compare at now < 0

let sooner expires_at earliest =
  if Float.compare expires_at 0.0 > 0 then Float.min expires_at earliest else earliest

let note_added (store : store) ~expires_at =
  match store.next_expiry with
  | Expiry_unscanned -> ()
  | Expires_no_earlier_than earliest ->
    store.next_expiry <- Expires_no_earlier_than (sooner expires_at earliest)

let forget_scan (store : store) = store.next_expiry <- Expiry_unscanned

let record_scan (store : store) =
  let earliest =
    Hashtbl.fold (fun _ (post : post) acc -> sooner post.expires_at acc) store.posts infinity
  in
  let earliest =
    Hashtbl.fold (fun _ (comment : comment) acc -> sooner comment.expires_at acc)
      store.comments earliest
  in
  store.next_expiry <- Expires_no_earlier_than earliest

let remove_dependents store batch =
  if Ids.is_empty batch.posts && Ids.is_empty batch.comments then 0, 0
  else
    let removed = function
      | Reaction_post_target pid -> Ids.mem (Post_id.to_string pid) batch.posts
      | Reaction_comment_target cid -> Ids.mem (Comment_id.to_string cid) batch.comments
    in
    let reactions = Hashtbl.fold (fun key (reaction : reaction) keys ->
      if removed reaction.target then key :: keys else keys) store.reactions [] in
    let votes = Hashtbl.fold (fun key _ keys ->
      match Board_vote_key.of_string key with
      | Some vote when removed (Board_vote_key.target vote) -> key :: keys
      | None | Some _ -> keys) store.vote_log [] in
    List.iter (Hashtbl.remove store.reactions) reactions;
    List.iter (Hashtbl.remove store.vote_log) votes;
    List.length reactions, List.length votes
