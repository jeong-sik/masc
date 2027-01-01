
module Nat =
 struct
 end

type scope =
| Binding
| Provider
| Model

type source =
| Override
| Capability
| Override_clamped_by_capability
| Provider_override
| Binding_override
| Provider_override_clamped_by_capability
| Binding_override_clamped_by_capability

(** val declared :
    int option -> int option -> int option -> (scope * int) option **)

let declared binding provider model =
  match binding with
  | Some n -> Some (Binding, n)
  | None ->
    (match provider with
     | Some n -> Some (Provider, n)
     | None -> Stdlib.Option.map (fun n -> (Model, n)) model)

(** val origin : scope -> bool -> source **)

let origin where_from clamped =
  match where_from with
  | Binding ->
    if clamped
    then Binding_override_clamped_by_capability
    else Binding_override
  | Provider ->
    if clamped
    then Provider_override_clamped_by_capability
    else Provider_override
  | Model -> if clamped then Override_clamped_by_capability else Override

(** val positive : int option -> int option **)

let positive = function
| Some n -> if (<) 0 n then Some n else None
| None -> None

(** val effective :
    (scope * int) option -> int option -> (int * source) option **)

let effective selected capability =
  match selected with
  | Some p ->
    let (s, n) = p in
    if (<) 0 n
    then (match positive capability with
          | Some cap -> Some ((Stdlib.Int.min n cap), (origin s ((<) cap n)))
          | None -> Some (n, (origin s false)))
    else None
  | None -> Stdlib.Option.map (fun n -> (n, Capability)) (positive capability)

(** val requested : int -> int option -> int * int **)

let requested runtime = function
| Some n -> (n, (Stdlib.Int.min n runtime))
| None -> (runtime, runtime)

(** val tighter : ('a1 -> int) -> 'a1 -> 'a1 -> 'a1 **)

let tighter size current next =
  if (<) (size next) (size current) then next else current

(** val admits_spare : int -> int option -> bool **)

let admits_spare floor = function
| Some n -> (<=) floor n
| None -> false

type 'a compaction =
| No_compaction_observed
| Compacted
| Compaction_unknown of 'a

(** val combine_compaction :
    'a1 compaction -> 'a1 compaction -> 'a1 compaction **)

let combine_compaction first second =
  match first with
  | No_compaction_observed -> second
  | Compacted -> first
  | Compaction_unknown _ ->
    (match second with
     | No_compaction_observed -> first
     | Compacted -> second
     | Compaction_unknown _ -> first)

(** val refresh_required : 'a1 compaction -> bool **)

let refresh_required = function
| No_compaction_observed -> false
| Compacted -> true
| Compaction_unknown _ -> true
