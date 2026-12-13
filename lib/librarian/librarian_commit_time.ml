module Clock = Librarian_recovery_laws.Clock

let valid at =
  Float.is_finite at && at >= 0. && Result.is_ok (Time_codec.rfc3339_of_unix_checked at)
;;

let check ~at ~added =
  let first (fact : Keeper_memory_os_types.fact) = fact.first_seen in
  let last (fact : Keeper_memory_os_types.fact) = fact.last_seen in
  match Clock.check valid first last at added with
  | None -> Ok ()
  | Some problem ->
    let field = match problem with
      | Row_time -> "at"
      | First_seen -> "added.first_seen"
      | Last_seen -> "added.last_seen"
    in
    Error (field ^ " must be nonnegative Unix seconds in the RFC 3339 range")
;;
