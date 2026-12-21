module Series = Tool_metrics_series
module By_keeper = Set_util.StringMap
module Names = Set_util.StringSet

type coverage = All_recorded | Attributed_only [@@deriving enumerate]

type measurement =
  { coverage : coverage
  ; stats : Series.stat
  }

type absence = Not_requested | Read_failed | Caller_omitted [@@deriving enumerate]
let coverage_code = function
  | All_recorded -> "all_recorded"
  | Attributed_only -> "attributed_only"
;;

let absence_code = function
  | Not_requested -> "not_requested"
  | Read_failed -> "read_failed"
  | Caller_omitted -> "caller_omitted"
;;

type t = Measured of measurement | Unobserved of absence

type index =
  { total : Series.stat
  ; coverage : coverage
  ; callers : Series.stat By_keeper.t
  ; exhaustive : bool
  }

type source = (index, absence) result

let source = function
  | None -> Error Not_requested
  | Some (Error _) -> Error Read_failed
  | Some (Ok (series : Series.t)) ->
    let callers, remaining =
      List.fold_left
        (fun (acc, left) (row : Series.caller_usage) ->
          By_keeper.add row.caller row.usage acc, left - row.usage.call_count)
        (By_keeper.empty, series.total.call_count - series.caller_unobserved_count)
        series.by_caller
    in
    let coverage =
      if series.caller_unobserved_count = 0 then All_recorded else Attributed_only
    in
    Ok { total = series.total; coverage; callers; exhaustive = remaining = 0 }
;;

let fleet = function
  | Error reason -> Unobserved reason
  | Ok {total; _} -> Measured {coverage = All_recorded; stats = total}
;;

let caller index name =
  match By_keeper.find_opt name index.callers with
  | Some stats -> Ok stats
  | None when index.exhaustive -> Ok Series.empty_stat
  | None -> Error Caller_omitted
;;

let selected source select =
  match source with
  | Error reason -> Unobserved reason
  | Ok index ->
    (match select index with
     | Error reason -> Unobserved reason
     | Ok stats -> Measured {coverage = index.coverage; stats})
;;

let keeper source name = selected source (fun index -> caller index name)

let pool source names =
  selected source (fun index ->
    let open Result.Syntax in
    Names.fold (fun name total ->
      let* member = caller index name in
      let* stats = total in
      Series.merge_disjoint stats member |> Result.map_error (fun _ -> Read_failed))
      (Names.of_list names) (Ok Series.empty_stat))
;;
