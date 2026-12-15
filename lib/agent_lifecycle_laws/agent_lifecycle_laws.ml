
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type status =
| Accepted
| Ready
| Running
| Completed
| Failed

type decision =
| Move
| Refresh
| Invalid
| Closed

(** val decide : status -> status -> decision **)

let decide current requested =
  match current with
  | Accepted ->
    (match requested with
     | Accepted -> Refresh
     | Ready -> Move
     | Running -> Invalid
     | Completed -> Invalid
     | Failed -> Move)
  | Ready ->
    (match requested with
     | Accepted -> Invalid
     | Ready -> Refresh
     | Running -> Move
     | Completed -> Invalid
     | Failed -> Move)
  | Running ->
    (match requested with
     | Accepted -> Invalid
     | Ready -> Move
     | Running -> Refresh
     | Completed -> Move
     | Failed -> Move)
  | Completed -> Closed
  | Failed -> Closed

(** val terminal : status -> bool **)

let terminal s =
  match decide s s with
  | Move -> false
  | Refresh -> false
  | Invalid -> false
  | Closed -> true

(** val successors : status -> status list **)

let successors s =
  filter (fun t ->
    match decide s t with
    | Move -> true
    | Refresh -> false
    | Invalid -> false
    | Closed -> false)
    (Accepted :: (Ready :: (Running :: (Completed :: (Failed :: [])))))

module Snapshot =
 struct
  (** val prefer : 'a1 option -> 'a1 option -> 'a1 option **)

  let prefer first fallback =
    match first with
    | Some value -> Some value
    | None -> fallback

  (** val owner : 'a1 -> 'a1 option -> 'a1 option -> 'a1 option **)

  let owner agent previous supplied =
    prefer supplied (prefer previous (Some agent))
 end

module Recovery =
 struct
  (** val route :
      ('a1 -> 'a1 -> bool) -> ('a1 -> bool) -> 'a1 -> 'a1 -> 'a1 option ->
      'a1 list option **)

  let route equal final ready running = function
  | Some s ->
    if final s
    then None
    else if equal s running
         then Some []
         else if equal s ready
              then Some (running :: [])
              else Some (ready :: (running :: []))
  | None -> Some (ready :: (running :: []))
 end

module Invocation =
 struct
  (** val current_trace :
      'a1 option option -> (unit -> 'a1 option) -> 'a1 option **)

  let current_trace scope snapshot =
    match scope with
    | Some worker -> worker
    | None -> snapshot ()

  (** val event_id : 'a1 option -> (unit -> 'a1) -> 'a1 **)

  let event_id worker fresh =
    match worker with
    | Some id -> id
    | None -> fresh ()

  type entry =
  | Full
  | Single

  type 'e outcome =
  | Answer
  | Terminal_tool
  | Yielded
  | Returned_error of 'e
  | Raised of 'e

  type 'e action =
  | Finish
  | Continue
  | Fail of 'e

  (** val settle : entry -> 'a1 outcome -> 'a1 action * bool option **)

  let settle mode result0 =
    let notify = fun ok -> match mode with
                           | Full -> Some ok
                           | Single -> None in
    (match result0 with
     | Answer -> (Finish, (notify true))
     | Terminal_tool -> (Finish, (notify true))
     | Yielded -> (Continue, None)
     | Returned_error err -> ((Fail err), (notify false))
     | Raised err -> ((Fail err), None))
 end

module Input =
 struct
  (** val settle :
      ('a1 -> 'a2 * 'a2) -> ('a2 -> 'a2 -> bool) -> 'a3 -> 'a3 -> 'a1 option
      -> 'a1 -> ('a1, 'a3) result **)

  let settle key equal empty stale current supplied =
    match current with
    | Some owned ->
      let (run, request) = key owned in
      let (r, q) = key supplied in
      if (&&) (equal run r) (equal request q) then Ok owned else Error stale
    | None -> Error empty

  type ('r, 'state, 'e) settlement =
  | Refused of 'r
  | Unwritten of 'e
  | Stored of 'state

  (** val commit :
      ('a1 -> 'a3) -> ('a3 -> (unit, 'a4) result) -> ('a1, 'a2) result ->
      ('a2, 'a3, 'a4) settlement **)

  let commit prepare save = function
  | Ok owned ->
    let next = prepare owned in
    (match save next with
     | Ok _ -> Stored next
     | Error error -> Unwritten error)
  | Error reason -> Refused reason

  type ('state, 'e) acceptance =
  | Applied of 'state
  | Blocked of 'e
  | Superseded

  (** val accept :
      ('a1 option -> 'a1 -> ('a1, 'a2) result) -> 'a1 option -> 'a1 option ->
      bool -> (unit -> 'a3) -> ('a3 -> (unit, 'a4) result) -> ('a3, 'a4)
      acceptance **)

  let accept claim prior current output build write =
    match prior with
    | Some expected ->
      (match current with
       | Some _ ->
         (match commit (fun _ -> build ()) write (claim current expected) with
          | Refused _ -> Superseded
          | Unwritten err -> Blocked err
          | Stored next -> Applied next)
       | None ->
         let next = build () in
         if output
         then (match write next with
               | Ok _ -> Applied next
               | Error err -> Blocked err)
         else Applied next)
    | None ->
      (match current with
       | Some _ -> Superseded
       | None -> Applied (build ()))
 end

module Slot =
 struct
  type 'token command =
  | Enter of 'token
  | Leave of 'token

  (** val change :
      ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 command -> 'a1 option * bool **)

  let change same prior request =
    match prior with
    | Some owner0 ->
      (match request with
       | Enter _ -> (prior, false)
       | Leave caller ->
         if same owner0 caller then (None, true) else (prior, false))
    | None ->
      (match request with
       | Enter caller -> ((Some caller), true)
       | Leave _ -> (prior, false))
 end

module Handoff =
 struct
  type 'name decision =
  | Available
  | Empty
  | Duplicate of 'name
  | Conflict of 'name

  (** val check :
      ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 -> bool) -> 'a1 list -> 'a1 list ->
      'a1 decision **)

  let check equal blank reserved =
    let rec check0 seen = function
    | [] -> Available
    | n :: rest ->
      if equal n blank
      then Empty
      else if existsb (equal n) seen
           then Duplicate n
           else if reserved n then Conflict n else check0 (n :: seen) rest
    in check0

  (** val validate :
      ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1 -> bool) -> 'a1 list -> 'a1 decision **)

  let validate equal blank reserved =
    check equal blank reserved []
 end

module Fork =
 struct
  (** val evidence :
      ('a1 -> 'a2) -> ('a2 -> 'a2 -> bool) -> 'a2 option -> 'a1 option -> 'a1
      option **)

  let evidence key equal current completed =
    match current with
    | Some id ->
      (match completed with
       | Some run -> if equal id (key run) then Some run else None
       | None -> None)
    | None -> None

  (** val view : 'a1 option -> (unit -> 'a1) -> 'a1 **)

  let view saving read_locked =
    match saving with
    | Some before -> before
    | None -> read_locked ()
 end

module Authority =
 struct
  type use =
  | Pipeline
  | Reply
  | Delegate

  (** val permitted :
      ('a1 -> 'a1 -> bool) -> use -> 'a1 option -> 'a1 option -> bool **)

  let permitted same purpose active calling =
    match active with
    | Some expected ->
      (match calling with
       | Some current -> same expected current
       | None -> false)
    | None ->
      (match calling with
       | Some _ -> false
       | None ->
         (match purpose with
          | Pipeline -> true
          | Reply -> false
          | Delegate -> false))

  type ('sink, 'journal) target =
  | Memory
  | Caller of 'sink
  | Durable of 'journal

  (** val destination :
      ('a1 -> 'a1 -> bool) -> use -> 'a1 option -> 'a1 option -> 'a2 option
      -> 'a3 option -> ('a2, 'a3) target **)

  let destination same purpose active calling sink journal =
    match sink with
    | Some explicit -> Caller explicit
    | None ->
      (match journal with
       | Some scope ->
         if permitted same purpose active calling
         then Durable scope
         else Memory
       | None -> Memory)
 end

module Prompt =
 struct
  type decision =
  | Valid
  | Unbound
  | Missing
  | Changed
  | Different

  (** val verify :
      ('a1 -> 'a2 option) -> ('a1 -> 'a2 -> 'a3) -> ('a3 -> 'a3 -> bool) ->
      ('a2 -> 'a4 -> bool) -> ('a1 * 'a3) option -> 'a4 option -> decision **)

  let verify lookup fingerprint same matches binding supplied =
    match binding with
    | Some p ->
      let (i, expected) = p in
      (match lookup i with
       | Some stored ->
         if same expected (fingerprint i stored)
         then (match supplied with
               | Some prompt ->
                 if matches stored prompt then Valid else Different
               | None -> Valid)
         else Changed
       | None -> Missing)
    | None -> (match supplied with
               | Some _ -> Unbound
               | None -> Valid)
 end
