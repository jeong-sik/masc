type t = Runtime_config_projection.config_commit_order option ref

let create () = ref None

let admits latest order =
  match order, !latest with
  | Some order, Some newest
    when Runtime_config_projection.compare_config_commit_order order newest < 0 -> false
  | Some order, (Some _ | None) ->
    latest := Some order;
    true
  | None, (Some _ | None) -> true
;;
