
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



type 'writer route_to =
| Unavailable
| Use of 'writer
| Reserve

(** val route : bool -> 'a1 option -> (unit -> bool) -> 'a1 route_to **)

let route closed live registered =
  if closed
  then Unavailable
  else (match live with
        | Some writer -> Use writer
        | None -> if registered () then Reserve else Unavailable)

(** val start : bool -> (unit -> bool) -> bool **)

let start closed registered =
  (&&) (negb closed) (registered ())

type miss =
| Table_closed
| Not_registered

(** val explain : bool -> miss **)

let explain = function
| true -> Table_closed
| false -> Not_registered

(** val detach : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 option -> bool **)

let detach same retiring = function
| Some w -> same w retiring
| None -> false

type 'writer retirement =
| Protected
| Release
| Wait of 'writer

(** val removal : bool -> 'a1 option -> 'a1 retirement **)

let removal registered entry =
  if registered
  then Protected
  else (match entry with
        | Some w -> Wait w
        | None -> Release)

(** val first_answer : 'a1 option -> (unit -> 'a1 option) -> 'a1 option **)

let first_answer won peek =
  match won with
  | Some a -> Some a
  | None -> peek ()

type ('stop, 'line) recovery =
| Append_unconfirmed of 'stop
| Snapshot_pending of 'line

(** val recovery_stop : 'a1 -> ('a1, 'a2) recovery -> 'a1 **)

let recovery_stop unwritable = function
| Append_unconfirmed reason -> reason
| Snapshot_pending _ -> unwritable

(** val recovered_line : ('a1, 'a2) recovery -> 'a2 option **)

let recovered_line = function
| Append_unconfirmed _ -> None
| Snapshot_pending line -> Some line

module Owner =
 struct
  type ('key, 'writer) work =
  | Start of 'writer
  | Retire of 'key * 'writer

  type ('key, 'writer) action =
  | Run of 'writer
  | Wait of 'key * 'writer
  | Abort of 'writer
  | Release of 'key

  (** val route : bool -> ('a1, 'a2) work -> ('a1, 'a2) action **)

  let route closed = function
  | Start w -> if closed then Abort w else Run w
  | Retire (k, w) -> if closed then Release k else Wait (k, w)

  (** val eligible : bool -> bool -> (unit -> bool) -> bool **)

  let eligible closed claimed registered =
    (&&) ((&&) (negb closed) (negb claimed)) (negb (registered ()))

  (** val cleanup : ('a1, 'a2) work -> ('a1, 'a2) Either.t **)

  let cleanup = function
  | Start w -> Either.Right w
  | Retire (k, _) -> Either.Left k
 end
