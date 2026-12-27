type 'value entry =
  { stamp : string
  ; value : 'value
  ; expires_at : float
  ; seq : int
  }

type 'value t =
  { mu : Stdlib.Mutex.t
  ; max_entries : int
  ; ttl_s : float
  ; next_seq : int ref
  ; entries : (string, 'value entry) Hashtbl.t
  ; order : (string * int) Queue.t
  }

let create ~max_entries ~ttl_s =
  { mu = Stdlib.Mutex.create ()
  ; max_entries
  ; ttl_s
  ; next_seq = ref 0
  ; entries = Hashtbl.create max_entries
  ; order = Queue.create ()
  }
;;

let with_lock t f = Stdlib.Mutex.protect t.mu f

let rec prune_order_head t ~now =
  match Queue.peek_opt t.order with
  | None -> ()
  | Some (key, expected_seq) ->
    (match Hashtbl.find_opt t.entries key with
     | Some { seq; expires_at; _ } when seq = expected_seq && now <= expires_at -> ()
     | Some { seq; _ } when seq = expected_seq ->
       ignore (Queue.take_opt t.order);
       Hashtbl.remove t.entries key;
       prune_order_head t ~now
     | Some _ | None ->
       ignore (Queue.take_opt t.order);
       prune_order_head t ~now)
;;

let compact_order_if_needed t ~now =
  if Queue.length t.order > t.max_entries * 2
  then (
    let live = Queue.create () in
    Queue.iter
      (fun ((key, expected_seq) as item) ->
        match Hashtbl.find_opt t.entries key with
        | Some { seq; expires_at; _ } when seq = expected_seq && now <= expires_at ->
          Queue.add item live
        | Some { seq; _ } when seq = expected_seq -> Hashtbl.remove t.entries key
        | Some _ | None -> ())
      t.order;
    Queue.clear t.order;
    Queue.transfer live t.order)
;;

let rec evict_to_capacity t =
  if Hashtbl.length t.entries >= t.max_entries
  then (
    match Queue.take_opt t.order with
    | None -> ()
    | Some (oldest, expected_seq) ->
      (match Hashtbl.find_opt t.entries oldest with
       | Some { seq; _ } when seq = expected_seq -> Hashtbl.remove t.entries oldest
       | Some _ | None -> ());
      evict_to_capacity t)
;;

let find t ~key ~stamp =
  let now = Time_compat.now () in
  with_lock t (fun () ->
    match Hashtbl.find_opt t.entries key with
    | Some { stamp = kept_stamp; value; expires_at; _ }
      when now <= expires_at && String.equal kept_stamp stamp -> Some value
    | Some _ ->
      Hashtbl.remove t.entries key;
      None
    | None -> None)
;;

let keep t ~key ~stamp value =
  let now = Time_compat.now () in
  let expires_at = now +. t.ttl_s in
  with_lock t (fun () ->
    prune_order_head t ~now;
    if not (Hashtbl.mem t.entries key) then evict_to_capacity t;
    incr t.next_seq;
    let seq = !(t.next_seq) in
    Queue.add (key, seq) t.order;
    Hashtbl.replace t.entries key { stamp; value; expires_at; seq };
    compact_order_if_needed t ~now)
;;

let drop t ~key = with_lock t (fun () -> Hashtbl.remove t.entries key)

let read t ~key ~stamp ?(settled = fun _ -> true) source =
  match stamp () with
  | None ->
    drop t ~key;
    source ()
  | Some before ->
    (match find t ~key ~stamp:before with
     | Some value -> Ok value
     | None ->
       let result = source () in
       (match result with
        | Ok value when settled value && Option.equal String.equal (stamp ()) (Some before) ->
          keep t ~key ~stamp:before value
        | Ok _ | Error _ -> ());
       result)
;;
