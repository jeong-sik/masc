type failure = Not_a_work_tree | Head_failed of int | Branch_failed of int | Tags_failed of int

let succeeded = 0
let not_found = 1
let inside = "true"

let text output = Signal_text.strip (Signal_text.decode_text_mode output)

let check_work_tree ~exit_code output =
  if exit_code = succeeded && String.equal (text output) inside then Ok () else Error Not_a_work_tree

(* rev-parse and symbolic-ref with -q exit 1 for a ref they cannot name. *)
let optional_ref failed ~exit_code output =
  if exit_code = succeeded then Ok (Some (text output))
  else if exit_code = not_found then Ok None
  else Error (failed exit_code)

let head = optional_ref (fun code -> Head_failed code)
let branch = optional_ref (fun code -> Branch_failed code)

module Tags = Set.Make (String)

type tags = Tags.t

let tags ~exit_code output =
  if exit_code <> succeeded then Error (Tags_failed exit_code)
  else
    Ok
      (List.fold_left
         (fun tags line -> match Signal_text.strip line with "" -> tags | tag -> Tags.add tag tags)
         Tags.empty
         (Signal_text.splitlines (Signal_text.decode_text_mode output)))

type t = { head : string option; branch : string option; tags : tags }

type event =
  | Branch_changed of { previous : string option; branch : string option; head : string option }
  | Commit_changed of { previous : string option; head : string option; branch : string option }
  | Tags_changed of { added : string list; removed : string list; branch : string option; head : string option }

let diff ~previous current =
  let branch_changed =
    if Option.equal String.equal previous.branch current.branch then []
    else [ Branch_changed { previous = previous.branch; branch = current.branch; head = current.head } ] in
  let commit_changed =
    if Option.equal String.equal previous.head current.head then []
    else [ Commit_changed { previous = previous.head; head = current.head; branch = current.branch } ] in
  (* Tags.elements sorts by String.compare: code point order on UTF-8. *)
  let added = Tags.elements (Tags.diff current.tags previous.tags)
  and removed = Tags.elements (Tags.diff previous.tags current.tags) in
  let tags_changed =
    match added, removed with
    | [], [] -> []
    | _ :: _, _ | [], _ :: _ -> [ Tags_changed { added; removed; branch = current.branch; head = current.head } ] in
  branch_changed @ commit_changed @ tags_changed

let max_tags = 50
let transport = "git_watch"
let text_or_null = function Some text -> `String text | None -> `Null
let first count items = List.filteri (fun index _ -> index < count) items

let signal ~repo event =
  let name, fields =
    match event with
    | Branch_changed { previous; branch; head } ->
      ("branch_changed", [ ("previous_branch", text_or_null previous); ("branch", text_or_null branch); ("head", text_or_null head) ])
    | Commit_changed { previous; head; branch } ->
      ("commit_changed", [ ("previous_head", text_or_null previous); ("head", text_or_null head); ("branch", text_or_null branch) ])
    | Tags_changed { added; removed; branch; head } ->
      let names tags = `List (List.map (fun tag -> `String tag) (first max_tags tags)) in
      ( "tags_changed",
        [
          ("added", names added);
          ("removed", names removed);
          ("added_count", `Int (List.length added));
          ("removed_count", `Int (List.length removed));
          ("branch", text_or_null branch);
          ("head", text_or_null head);
        ] ) in
  (Signal_kind.Git_watch, (("transport", `String transport) :: ("event", `String name) :: fields) @ [ ("repo", `String repo) ])
