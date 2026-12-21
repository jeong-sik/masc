module Ids = Set.Make (String)

(* Slack has no "is this user a member" call, so the members are read a page
   at a time, and the read stops once every wanted id has been seen. *)
let among ~fetch_page wanted =
  let rec read ~cursor ~left ~found =
    if Ids.is_empty left then Ok found
    else
      match fetch_page ~cursor with
      | Error _ as error -> error
      | Ok ({ members; next_cursor } : Slack_rest_client.conversations_members_ok) ->
        let on_page = Ids.inter left (Ids.of_list members) in
        let found = Ids.union found on_page in
        let left = Ids.diff left on_page in
        (match next_cursor with
         | Some _ as cursor -> read ~cursor ~left ~found
         | None -> Ok found)
  in
  read ~cursor:None ~left:(Ids.of_list wanted) ~found:Ids.empty
  |> Result.map Ids.elements
