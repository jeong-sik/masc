module Signal = Patchbay_signal
module Mentions = Patchbay_slack_mentions
module By_id = Map.Make (String)

(* One reserved first line. No search in TOML values or ordinary comments.
   The header contains no Slack IDs and cannot grant anyone admission. *)
let prefix = "# masc.slack-mentions "

type t = { version : int; grants : (string * string) list } [@@deriving yojson]

let encode ~previous ~cables toml =
  let previous = lazy (
    List.fold_left (fun map (c : Signal.cable) -> By_id.add c.id c map)
      By_id.empty previous)
  in
  let identity (c : Signal.cable) =
    let open Option.Syntax in
    let* old = By_id.find_opt c.id (Lazy.force previous) in
    let* allow = Signal.slack_mentions old.filter in
    if Patchbay_cable_changes.same_route old c then Mentions.generation allow else None
  in
  let grants = List.filter_map (fun (c : Signal.cable) ->
    Option.map (fun _ ->
      let id = match identity c with Some id -> id | None -> Random_id.uuid_v7 () in
      c.id, id) (Signal.slack_mentions c.filter)) cables
  in
  match grants with
  | [] -> toml
  | _ :: _ ->
    prefix ^ Yojson.Safe.to_string (to_yojson { version = 1; grants }) ^ "\n" ^ toml
;;

let malformed = Error "invalid Slack mention generation header"

let restore toml cables =
  if not (String.starts_with ~prefix toml) then Ok cables
  else
    let start = String.length prefix in
    let stop = Option.value (String.index_opt toml '\n') ~default:(String.length toml) in
    match Yojson.Safe.from_string (String.sub toml start (stop - start)) with
    | exception Yojson.Json_error _ -> malformed
    | json ->
      let open Result.Syntax in
      let* { version; grants } = of_yojson json in
      let ids = By_id.of_list grants in
      if version <> 1 || grants = [] || By_id.cardinal ids <> List.length grants then malformed
      else
        let rec attach ids acc = function
          | [] -> if By_id.is_empty ids then Ok (List.rev acc) else malformed
          | (c : Signal.cable) :: rest ->
            match c.filter with
            | Filter_slack_mentions { writers; allow } ->
              let* id = Option.to_result ~none:"missing Slack mention generation"
                  (By_id.find_opt c.id ids) in
              let* allow = Mentions.restore_generation allow id in
              let filter = Signal.Filter_slack_mentions { writers; allow } in
              attach (By_id.remove c.id ids) ({ c with filter } :: acc) rest
            | Filter_any | Filter_writers _ | Filter_channels _ | Filter_effects _
            | Filter_verdict _ | Filter_tool_name _ | Filter_goal_id _ | Filter_group_goals _ | Filter_has_ref _ ->
              attach ids (c :: acc) rest
        in
        attach ids [] cables
;;
