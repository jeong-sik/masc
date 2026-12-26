type files =
  { identity : Digestif.SHA256.t
  ; known_hosts : Digestif.SHA256.t
  }

let files ~identity ~known_hosts =
  { identity = Digestif.SHA256.digest_string identity
  ; known_hosts = Digestif.SHA256.digest_string known_hosts
  }
;;

let same_files a b =
  Digestif.SHA256.equal a.identity b.identity
  && Digestif.SHA256.equal a.known_hosts b.known_hosts
;;

type let_go =
  | Files_changed
  | Files_unreadable
  | Served_long_enough
  | Silent
  | Session_refused

type 'c held =
  { connection : 'c
  ; files : files
  ; users : int
  }

type 'c draining =
  { leaving : 'c
  ; still_used_by : int
  ; why : let_go
  }

type 'c accepting =
  | Nothing
  | Opening of 'c held
  | Open of 'c held

type 'c t =
  | Serving of
      { accepting : 'c accepting
      ; draining : 'c draining list
      }
  | Cut

type 'c after =
  { plan : 'c t
  ; finish : ('c * let_go) list
  }

type 'c use =
  | Use of 'c
  | Wait of 'c
  | Start of 'c
  | Cut_off

let none = Serving { accepting = Nothing; draining = [] }
let cut = Cut
let unchanged plan = { plan; finish = [] }
let one_more held = { held with users = held.users + 1 }
let one_less held = { held with users = held.users - 1 }

(* A connection that takes no more commands: it ends at once when no command
   uses it, and otherwise with the last one that does. *)
let set_aside held why draining =
  if held.users = 0
  then draining, [ held.connection, why ]
  else { leaving = held.connection; still_used_by = held.users; why } :: draining, []
;;

let want plan files ~fresh =
  match plan with
  | Cut -> unchanged plan, Cut_off
  | Serving { accepting; draining } ->
    let start draining finish =
      let connection = fresh () in
      let accepting = Opening { connection; files; users = 1 } in
      { plan = Serving { accepting; draining }; finish }, Start connection
    in
    (match accepting with
     | Nothing -> start draining []
     | Opening held ->
       unchanged (Serving { accepting = Opening (one_more held); draining }), Wait held.connection
     | Open held when same_files held.files files ->
       unchanged (Serving { accepting = Open (one_more held); draining }), Use held.connection
     | Open held ->
       let draining, finish = set_aside held Files_changed draining in
       start draining finish)
;;

let join plan connection =
  match plan with
  | Cut -> plan
  | Serving { accepting = Opening held; draining } when held.connection == connection ->
    Serving { accepting = Opening (one_more held); draining }
  | Serving { accepting = Open held; draining } when held.connection == connection ->
    Serving { accepting = Open (one_more held); draining }
  | Serving { accepting = (Nothing | Opening _ | Open _) as accepting; draining } ->
    let draining =
      List.map
        (fun other ->
          if other.leaving == connection
          then { other with still_used_by = other.still_used_by + 1 }
          else other)
        draining
    in
    Serving { accepting; draining }
;;

let leave plan connection =
  match plan with
  | Cut -> unchanged plan
  | Serving { accepting = Opening held; draining } when held.connection == connection ->
    unchanged (Serving { accepting = Opening (one_less held); draining })
  | Serving { accepting = Open held; draining } when held.connection == connection ->
    unchanged (Serving { accepting = Open (one_less held); draining })
  | Serving { accepting = (Nothing | Opening _ | Open _) as accepting; draining } ->
    let draining, finish =
      List.partition_map
        (fun other ->
          if other.leaving != connection
          then Either.Left other
          else if other.still_used_by > 1
          then Either.Left { other with still_used_by = other.still_used_by - 1 }
          else Either.Right (other.leaving, other.why))
        draining
    in
    { plan = Serving { accepting; draining }; finish }
;;

let knows plan connection =
  match plan with
  | Cut -> false
  | Serving { accepting = Opening held | Open held; draining = _ }
    when held.connection == connection -> true
  | Serving { accepting = Nothing | Opening _ | Open _; draining } ->
    List.exists (fun other -> other.leaving == connection) draining
;;

let want_after_opening plan connection files ~fresh =
  if not (knows plan connection)
  then None
  else (
    let left = leave plan connection in
    let next, use = want left.plan files ~fresh in
    Some ({ next with finish = left.finish @ next.finish }, use))
;;

let opened plan connection =
  match plan with
  | Serving { accepting = Opening held; draining } when held.connection == connection ->
    Serving { accepting = Open held; draining }
  | Serving { accepting = Nothing | Opening _ | Open _; draining = _ } | Cut -> plan
;;

let release plan connection why =
  match plan with
  | Serving { accepting = Open held; draining } when held.connection == connection ->
    let draining, finish = set_aside held why draining in
    { plan = Serving { accepting = Nothing; draining }; finish }
  | Serving { accepting = Nothing | Opening _ | Open _; draining = _ } | Cut -> unchanged plan
;;

let files_unreadable plan =
  match plan with
  | Serving { accepting = Open held; draining = _ } ->
    release plan held.connection Files_unreadable
  | Serving { accepting = Nothing | Opening _; draining = _ } | Cut -> unchanged plan
;;

let ended plan connection =
  match plan with
  | Cut -> plan
  | Serving { accepting = Opening held | Open held; draining }
    when held.connection == connection -> Serving { accepting = Nothing; draining }
  | Serving { accepting = (Nothing | Opening _ | Open _) as accepting; draining } ->
    let draining = List.filter (fun other -> other.leaving != connection) draining in
    Serving { accepting; draining }
;;
