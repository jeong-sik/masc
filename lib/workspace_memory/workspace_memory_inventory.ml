type gap_reason =
  | Snapshot_read_failed
  | History_read_failed
  | History_unreadable_entries
  | History_head_unconfirmed
  | History_sequence_unconfirmed
  | Store_mismatch
  | Writer_busy
  | Writer_changed
  | Writer_stopped
  | Writer_offline
  | Writer_not_started
  | Writer_booting
  | Writer_retired
  | Writer_snapshot_mismatch
  | Writer_history_mismatch
  | Unconfirmed

type gap =
  { reason : gap_reason
  ; also : gap_reason list
  ; detail : string
  }

let gap ?(also = []) reason detail = { reason; also; detail }

type 'snapshot observation = Missing | Unavailable of gap | Available of 'snapshot

let unreadable detail = Unavailable (gap Snapshot_read_failed detail)
type absorbed = { earlier : Keeper_memory_os_types.fact; into : string }
type extent =
  | Full
  | Since_start of string list

type departures =
  { molted : Keeper_memory_os_types.fact list
  ; extent : extent
  ; absorbed : absorbed list
  }
type keeper =
  { keeper_id : string
  ; ordinary : Keeper_memory_os_current.t observation
  ; source_bound : Keeper_memory_source_current.t observation
  ; departures : departures observation
  }

module By_keeper = Map.Make (String)
module Ids = Set_util.StringSet

type authority = All | Unknown | Witnessed of Ids.t
type source = Ordinary_claim of string | File_claim
type support = (authority * authority) By_keeper.t

let authority = function Missing | Available _ -> All | Unavailable _ -> Unknown

let support keepers =
  List.fold_left
    (fun index (keeper : keeper) ->
       let ordinary =
         match keeper.ordinary, keeper.departures with
         | Unavailable _, _ | _, Unavailable _ -> Unknown
         | _, Available { extent = Since_start hashes; _ } -> Witnessed (Ids.of_list hashes)
         | _, (Available { extent = Full; _ } | Missing) -> All
       in
       let permissions = ordinary, authority keeper.source_bound in
       (* Discovery is unique by Keeper. A conflicting input to a
          direct reconciliation cannot establish absence. *)
       By_keeper.update keeper.keeper_id
         (function None -> Some permissions | Some _ -> Some (Unknown, Unknown)) index)
    By_keeper.empty keepers
;;

let may_retire support ~keeper_id ~source ~current ~kept =
  let decide = Librarian_observation_laws.may_vanish current kept in
  match By_keeper.find_opt keeper_id support with
  | None -> decide false true false
  | Some (ordinary, file) ->
    let permission = match source with Ordinary_claim _ -> ordinary | File_claim -> file in
    match permission, source with
    | Unknown, _ -> decide true false false
    | All, _ -> decide false true false
    | Witnessed hashes, Ordinary_claim hash -> decide false false (Ids.mem hash hashes)
    | Witnessed _, File_claim -> decide true false false
;;
