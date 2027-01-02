(* See keeper_tool_call_window.mli. *)

open Result.Syntax
module View = Keeper_tool_call_view

type t =
  { keeper : string
  ; from : float
  ; until : float
  ; truncated : bool
  ; ledger_from : float option
  ; count : int
  ; status : View.source_status
  ; rows : View.row list
  }

let window ~config ~keeper_name ~from ~until ~truncated ~ledger_from ?(unreadable = []) rows =
  let status =
    View.source_status
      ~period:(from, until)
      ~masc_root:(Workspace.masc_dir config)
      ~keeper_name
      ~now:(Time_compat.now ())
      ~unreadable
      rows
  in
  let count = List.length rows + List.length unreadable in
  { keeper = keeper_name; from; until; truncated; ledger_from; count; status; rows }
;;

let between ~config ~keeper_name ~from ~until ~limit =
  let* { Keeper_tool_call_index.entries; truncated; ledger_from } =
    View.entries_between ~config ~keeper_name ~from ~until ~limit
  in
  let rows, unreadable = View.readable_rows entries in
  Ok (window ~config ~keeper_name ~from ~until ~truncated ~ledger_from ~unreadable rows)
;;

let unavailable result = Result.map_error (fun detail -> View.Store_unavailable detail) result

let of_attached read ~config ~keeper_name ~from ~until ~limit =
  if until < from
  then Error (View.Invalid_request "the window ends before it starts")
  else
    let* { Keeper_tool_call_index.entries; truncated; ledger_from } =
      unavailable (read ~config ~keeper_name ~from ~until ~limit)
    in
    let* rows = View.rows_of_entries entries in
    Ok (window ~config ~keeper_name ~from ~until ~truncated ~ledger_from rows)
;;

let connector_calls = of_attached Keeper_connector_turns.read_attached_calls
let connector_failures = of_attached Keeper_connector_turns.read_failures

type turn =
  { turn_ref : Ids.Turn_ref.t
  ; clock_reversed : bool
  ; window : t
  }

let of_turn ~config ~keeper_name ~turn_ref ~limit =
  let* found =
    unavailable (Keeper_connector_turns.read_calls ~config ~keeper_name ~turn_ref ~limit)
  in
  match found with
  | None -> Ok None
  | Some { Keeper_connector_turns.from; until; entries; truncated; ledger_from; clock_reversed } ->
    let* rows = View.rows_of_entries entries in
    let window =
      window ~config ~keeper_name ~from ~until ~truncated ~ledger_from rows
    in
    Ok (Some { turn_ref; clock_reversed; window })
;;
