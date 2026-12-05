open Result.Syntax

let schema = "masc.artifact_draft.v3"

module Block_id_map = Map.Make (struct
    type t = Draft_block.Block_id.t
    let compare = Draft_block.Block_id.compare
  end)

module Block_id_set = Set.Make (struct
    type t = Draft_block.Block_id.t
    let compare = Draft_block.Block_id.compare
  end)

module Request_id_map = Map.Make (struct
    type t = Draft_block.Draft_request_id.t
    let compare = Draft_block.Draft_request_id.compare
  end)

module Int_map = Map.Make (Int)

type target =
  { artifact_id : string
  ; generation : string
  }

let equal_target a b =
  String.equal a.artifact_id b.artifact_id
  && String.equal a.generation b.generation

type block =
  { id : Draft_block.Block_id.t
  ; parent : Draft_block.Block_id.t option
  ; body : Draft_block.body
  ; rev : int
  ; edited_by : string
  ; edited_at : string
  }

type export_record =
  { format : Export_format.t
  ; attachment : Draft_block.Attachment_id.t
  ; draft_revision : int
  ; actor : string
  ; at : string
  }

let equal_export_record a b =
  Export_format.equal a.format b.format
  && Draft_block.Attachment_id.equal a.attachment b.attachment
  && a.draft_revision = b.draft_revision
  && String.equal a.actor b.actor
  && String.equal a.at b.at

type t =
  { target : target
  ; base_publication : int
  ; base_sha256 : string
  ; rev : int
  ; blocks : block list
  ; discussion : Artifact_discussion.event list
  ; exports : export_record list
  }

type position =
  { parent : Draft_block.Block_id.t option
  ; after : Draft_block.Block_id.t option
  }

type op =
  | Insert of
      { id : Draft_block.Block_id.t
      ; at : position
      ; body : Draft_block.body
      }
  | Update of
      { id : Draft_block.Block_id.t
      ; body : Draft_block.body
      }
  | Move of
      { id : Draft_block.Block_id.t
      ; at : position
      }
  | Delete of Draft_block.Block_id.t

type save =
  { target : target
  ; expected : int
  ; request : Draft_block.Draft_request_id.t
  ; ops : op list
  ; answering : string option
  }

type structure_problem =
  | Parent_not_toggle
  | Has_children
  | Cycle

type conflict_reason =
  | Overlap of Draft_block_diff3.hunk list
  | Kind_changed
  | Deleted_meanwhile
  | Changed_meanwhile
  | Anchor_gone
  | Structure of structure_problem

type block_conflict =
  { block : Draft_block.Block_id.t
  ; reason : conflict_reason
  }

type invalid =
  | Empty_batch
  | Unknown_block of Draft_block.Block_id.t
  | Expected_ahead
  | Id_taken of Draft_block.Block_id.t
  | Attachment_unreadable of Draft_block.Attachment_id.t
  | Unknown_thread of string
  | Request_reused

type save_unavailable =
  | Invalid_actor
  | Invalid_artifact_id
  | Draft_missing
  | Body_too_large
  | Journal_undecodable of string
  | Storage_failure of string

type save_result =
  | Saved of
      { rev : int
      ; blocks : block list
      ; merged : Draft_block.Block_id.t list
      }
  | Conflict of
      { current_rev : int
      ; conflicts : block_conflict list
      ; merged : block list
      }
  | Generation_changed of target
  | Invalid of invalid
  | Unavailable of save_unavailable
  | Commit_uncertain

type delta =
  { from_rev : int
  ; rev : int
  ; changed_blocks : block list
  ; deleted_blocks : Draft_block.Block_id.t list
  ; block_order : Draft_block.Block_id.t list
  }

type journal_entry =
  | Opened of
      { target : target
      ; base_publication : int
      ; base_sha256 : string
      ; blocks : block list
      ; actor : string
      ; at : string
      }
  | Saved_entry of
      { rev : int
      ; request : Draft_block.Draft_request_id.t
      ; fingerprint : string
      ; actor : string
      ; at : string
      ; changed_blocks : block list
      ; deleted_ids : Draft_block.Block_id.t list
      ; block_order : Draft_block.Block_id.t list
      ; merged_ids : Draft_block.Block_id.t list
      ; answering : string option
      }
  | Discussed of
      { event : Artifact_discussion.event
      ; rev : int option
      ; changed_block : block option
      }
  | Published of
      { publication : int
      ; base_sha256 : string
      ; draft_revision : int
      ; actor : string
      ; at : string
      }
  | Exported of
      { format : Export_format.t
      ; attachment : Draft_block.Attachment_id.t
      ; draft_revision : int
      ; actor : string
      ; at : string
      }

type recorded_request =
  { fingerprint : string
  ; rev : int
  ; saved_blocks : block list
  ; merged_ids : Draft_block.Block_id.t list
  }

type history =
  { current : t
  ; ever_seen_ids : Block_id_set.t
  ; blocks_by_rev : block list Int_map.t
  ; committed_requests : recorded_request Request_id_map.t
  }

let current h = h.current
let blocks_at_rev h rev = Int_map.find_opt rev h.blocks_by_rev

let equal_block_id_opt a b =
  match a, b with
  | None, None -> true
  | Some x, Some y -> Draft_block.Block_id.equal x y
  | None, Some _ | Some _, None -> false

let is_toggle_body (body : Draft_block.body) =
  match body with
  | Draft_block.Toggle _ -> true
  | Draft_block.Heading _
  | Draft_block.Paragraph _
  | Draft_block.Bullets _
  | Draft_block.Numbered _
  | Draft_block.Checklist _
  | Draft_block.Table _
  | Draft_block.Code _
  | Draft_block.Quote _
  | Draft_block.Callout _
  | Draft_block.Media _
  | Draft_block.Youtube _
  | Draft_block.Math _
  | Draft_block.Divider ->
    false

let find_block draft id =
  List.find_opt (fun (b : block) -> Draft_block.Block_id.equal b.id id) draft.blocks

let valid_nonblank label s =
  if String.trim s <> "" && String.is_valid_utf_8 s then Ok ()
  else Error (label ^ " must be nonblank UTF-8")

let valid_target (target : target) =
  if not (Published_artifact.valid_id target.artifact_id) then
    Error "invalid artifact id"
  else if not (Result.is_ok (Draft_block.Draft_request_id.of_string target.generation)) then
    Error "invalid draft generation"
  else Ok ()

let valid_block_fields (b : block) =
  let* () =
    if b.rev >= 0 then Ok () else Error "block rev must be non-negative"
  in
  let* () = valid_nonblank "edited_by" b.edited_by in
  valid_nonblank "edited_at" b.edited_at

let blocks_of_doc_nodes ~actor ~at nodes =
  let rec flatten parent acc = function
    | [] -> acc
    | (node : Draft_block_markdown.doc_node) :: rest ->
      let id = Draft_block.Block_id.fresh () in
      let b =
        { id
        ; parent
        ; body = node.body
        ; rev = 0
        ; edited_by = actor
        ; edited_at = at
        }
      in
      let acc = b :: acc in
      let acc = flatten (Some id) acc node.children in
      flatten parent acc rest
  in
  List.rev (flatten None [] nodes)

let doc_nodes_of_blocks (blocks : block list) =
  let by_id =
    List.fold_left
      (fun acc (b : block) -> Block_id_map.add b.id b acc)
      Block_id_map.empty blocks
  in
  let rec validate_structure seen = function
    | [] -> Ok ()
    | (b : block) :: rest ->
      if Block_id_set.mem b.id seen then
        Error "duplicate block id in draft"
      else
        let* () =
          match b.parent with
          | None -> Ok ()
          | Some p ->
            (match Block_id_map.find_opt p by_id with
             | None -> Error "block references missing parent"
             | Some parent_block ->
               if is_toggle_body parent_block.body then Ok ()
               else Error "block parent is not a toggle")
        in
        validate_structure (Block_id_set.add b.id seen) rest
  in
  let* () = validate_structure Block_id_set.empty blocks in
  let children_of parent_opt =
    List.filter
      (fun (b : block) -> equal_block_id_opt b.parent parent_opt)
      blocks
  in
  let rec build visiting parent_opt =
    let kids = children_of parent_opt in
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | (b : block) :: rest ->
        if Block_id_set.mem b.id visiting then
          Error "cycle detected in draft block parent pointers"
        else
          let* sub = build (Block_id_set.add b.id visiting) (Some b.id) in
          let* () =
            match sub with
            | [] -> Ok ()
            | _ :: _ ->
              if is_toggle_body b.body then Ok ()
              else Error "non-toggle block cannot have children"
          in
          let node = { Draft_block_markdown.body = b.body; children = sub } in
          loop (node :: acc) rest
    in
    loop [] kids
  in
  let* roots = build Block_id_set.empty None in
  let rec count_nodes acc = function
    | [] -> acc
    | (n : Draft_block_markdown.doc_node) :: rest ->
      count_nodes (count_nodes (acc + 1) n.children) rest
  in
  if count_nodes 0 roots <> List.length blocks then
    Error "disconnected cycle in draft block parent pointers"
  else Ok roots

let render_blocks blocks =
  let* nodes = doc_nodes_of_blocks blocks in
  Ok (Draft_block_markdown.render nodes)

let render_markdown (draft : t) = render_blocks draft.blocks

let render_at_rev history rev =
  match blocks_at_rev history rev with
  | None -> Error (Printf.sprintf "unknown draft revision %d" rev)
  | Some blocks -> render_blocks blocks

let delta history ~since =
  let cur = history.current in
  if since < 0 || since > cur.rev then None
  else if since = cur.rev then
    Some
      { from_rev = since
      ; rev = cur.rev
      ; changed_blocks = []
      ; deleted_blocks = []
      ; block_order = List.map (fun (b : block) -> b.id) cur.blocks
      }
  else
    match blocks_at_rev history since with
    | None -> None
    | Some old_blocks ->
      let old_map =
        List.fold_left
          (fun acc (b : block) -> Block_id_map.add b.id b acc)
          Block_id_map.empty old_blocks
      in
      let cur_ids =
        List.fold_left
          (fun acc (b : block) -> Block_id_set.add b.id acc)
          Block_id_set.empty cur.blocks
      in
      let changed_blocks =
        List.filter
          (fun (b : block) ->
             match Block_id_map.find_opt b.id old_map with
             | None -> true
             | Some old ->
               b.rev > since
               || not (equal_block_id_opt old.parent b.parent)
               || not (Draft_block.equal_body old.body b.body))
          cur.blocks
      in
      let deleted_blocks =
        List.filter_map
          (fun (old : block) ->
             if Block_id_set.mem old.id cur_ids then None else Some old.id)
          old_blocks
      in
      Some
        { from_rev = since
        ; rev = cur.rev
        ; changed_blocks
        ; deleted_blocks
        ; block_order = List.map (fun (b : block) -> b.id) cur.blocks
        }

let attachments_of_save (save : save) =
  let add_unique acc att =
    if List.exists (Draft_block.Attachment_id.equal att) acc then acc
    else att :: acc
  in
  let rec loop acc = function
    | [] -> List.rev acc
    | (Insert { body; _ } | Update { body; _ }) :: rest ->
      let acc =
        List.fold_left add_unique acc (Draft_block.attachments_of_body body)
      in
      loop acc rest
    | (Move _ | Delete _) :: rest -> loop acc rest
  in
  loop [] save.ops

(* Tree-order manipulation helpers for apply_save *)

let map_of_blocks blocks =
  List.fold_left
    (fun acc (b : block) -> Block_id_map.add b.id b acc)
    Block_id_map.empty blocks

let is_self_or_descendant ~blocks ~ancestor candidate =
  let by_id = map_of_blocks blocks in
  let rec walk visited id =
    if Draft_block.Block_id.equal id ancestor then true
    else if Block_id_set.mem id visited then false
    else
      match Block_id_map.find_opt id by_id with
      | None -> false
      | Some b ->
        (match b.parent with
         | None -> false
         | Some p -> walk (Block_id_set.add id visited) p)
  in
  walk Block_id_set.empty candidate

let has_children_in ~blocks id =
  List.exists
    (fun (b : block) -> equal_block_id_opt b.parent (Some id))
    blocks

let extract_subtree blocks root_id =
  let in_sub (b : block) =
    is_self_or_descendant ~blocks ~ancestor:root_id b.id
  in
  let sub, rest = List.partition in_sub blocks in
  sub, rest

let insert_subtree_at ~blocks ~at:(pos : position) subtree =
  match pos.after with
  | Some after_id ->
    (* Insert right after the entire subtree rooted at [after_id]. *)
    let rec split_before acc = function
      | [] -> List.rev acc, []
      | (b : block) :: rest when Draft_block.Block_id.equal b.id after_id ->
        split_after (b :: acc) rest
      | b :: rest -> split_before (b :: acc) rest
    and split_after acc = function
      | [] -> List.rev acc, []
      | (b : block) :: rest
        when is_self_or_descendant ~blocks ~ancestor:after_id b.id ->
        split_after (b :: acc) rest
      | remaining -> List.rev acc, remaining
    in
    let before, after = split_before [] blocks in
    before @ subtree @ after
  | None ->
    (match pos.parent with
     | None -> subtree @ blocks
     | Some parent_id ->
       let rec loop acc = function
         | [] -> List.rev acc @ subtree
         | (b : block) :: rest when Draft_block.Block_id.equal b.id parent_id ->
           List.rev (b :: acc) @ subtree @ rest
         | b :: rest -> loop (b :: acc) rest
       in
       loop [] blocks)

let replace_block_in blocks updated =
  List.map
    (fun (b : block) ->
       if Draft_block.Block_id.equal b.id updated.id then updated else b)
    blocks

(* Strict JSON codecs *)

let exact_object allowed = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.length names <> List.length (List.sort_uniq String.compare names) then
      Error "duplicate JSON fields"
    else if List.exists (fun n -> not (List.mem n allowed)) names then
      Error "unknown JSON field"
    else Ok fields
  | _ -> Error "expected a JSON object"

let req_string key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> Ok s
  | _ -> Error (key ^ " must be a string")

let opt_string key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (key ^ " must be a string or null")

let req_int key fields =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | _ -> Error (key ^ " must be an integer")

let opt_int key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (key ^ " must be an integer or null")

let list_map_result f xs =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | x :: rest ->
      let* y = f x in
      loop (y :: acc) rest
  in
  loop [] xs

let target_to_json (target : target) =
  `Assoc
    [ "artifact_id", `String target.artifact_id
    ; "generation", `String target.generation
    ]

let target_of_json json =
  let* fields = exact_object [ "artifact_id"; "generation" ] json in
  let* artifact_id = req_string "artifact_id" fields in
  let* generation = req_string "generation" fields in
  let target = { artifact_id; generation } in
  let* () = valid_target target in
  Ok target

let opt_block_id_to_json = function
  | None -> `Null
  | Some id -> `String (Draft_block.Block_id.to_string id)

let opt_block_id_of_field key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String raw) ->
    let* id = Draft_block.Block_id.of_string raw in
    Ok (Some id)
  | Some _ -> Error (key ^ " must be a block id string or null")

let block_to_json (b : block) =
  `Assoc
    [ "id", `String (Draft_block.Block_id.to_string b.id)
    ; "parent", opt_block_id_to_json b.parent
    ; "body", Draft_block.body_to_json b.body
    ; "rev", `Int b.rev
    ; "edited_by", `String b.edited_by
    ; "edited_at", `String b.edited_at
    ]

let block_of_json json =
  let* fields =
    exact_object [ "id"; "parent"; "body"; "rev"; "edited_by"; "edited_at" ] json
  in
  let* id_raw = req_string "id" fields in
  let* id = Draft_block.Block_id.of_string id_raw in
  let* parent = opt_block_id_of_field "parent" fields in
  let* body_json =
    match List.assoc_opt "body" fields with
    | Some j -> Ok j
    | None -> Error "block requires body"
  in
  let* body = Draft_block.body_of_json body_json in
  let* rev = req_int "rev" fields in
  let* edited_by = req_string "edited_by" fields in
  let* edited_at = req_string "edited_at" fields in
  let b = { id; parent; body; rev; edited_by; edited_at } in
  let* () = valid_block_fields b in
  Ok b

let position_to_json (p : position) =
  `Assoc
    [ "parent", opt_block_id_to_json p.parent
    ; "after", opt_block_id_to_json p.after
    ]

let position_of_json json =
  let* fields = exact_object [ "parent"; "after" ] json in
  let* parent = opt_block_id_of_field "parent" fields in
  let* after = opt_block_id_of_field "after" fields in
  Ok { parent; after }

let op_to_json = function
  | Insert { id; at; body } ->
    `Assoc
      [ "op", `String "insert"
      ; "id", `String (Draft_block.Block_id.to_string id)
      ; "at", position_to_json at
      ; "body", Draft_block.body_to_json body
      ]
  | Update { id; body } ->
    `Assoc
      [ "op", `String "update"
      ; "id", `String (Draft_block.Block_id.to_string id)
      ; "body", Draft_block.body_to_json body
      ]
  | Move { id; at } ->
    `Assoc
      [ "op", `String "move"
      ; "id", `String (Draft_block.Block_id.to_string id)
      ; "at", position_to_json at
      ]
  | Delete id ->
    `Assoc
      [ "op", `String "delete"
      ; "id", `String (Draft_block.Block_id.to_string id)
      ]

let op_of_author_json ~is_keeper json =
  match json with
  | `Assoc fields ->
    let* kind = req_string "op" fields in
    (match kind with
     | "insert" ->
       let* fields = exact_object [ "op"; "id"; "at"; "body" ] json in
       let* id_raw = req_string "id" fields in
       let* id = Draft_block.Block_id.of_string id_raw in
       let* at_json =
         match List.assoc_opt "at" fields with
         | Some j -> Ok j
         | None -> Error "insert op requires at"
       in
       let* at = position_of_json at_json in
       let* body_json =
         match List.assoc_opt "body" fields with
         | Some j -> Ok j
         | None -> Error "insert op requires body"
       in
       let* body = Draft_block.body_of_author_json ~is_keeper body_json in
       Ok (Insert { id; at; body })
     | "update" ->
       let* fields = exact_object [ "op"; "id"; "body" ] json in
       let* id_raw = req_string "id" fields in
       let* id = Draft_block.Block_id.of_string id_raw in
       let* body_json =
         match List.assoc_opt "body" fields with
         | Some j -> Ok j
         | None -> Error "update op requires body"
       in
       let* body = Draft_block.body_of_author_json ~is_keeper body_json in
       Ok (Update { id; body })
     | "move" ->
       let* fields = exact_object [ "op"; "id"; "at" ] json in
       let* id_raw = req_string "id" fields in
       let* id = Draft_block.Block_id.of_string id_raw in
       let* at_json =
         match List.assoc_opt "at" fields with
         | Some j -> Ok j
         | None -> Error "move op requires at"
       in
       let* at = position_of_json at_json in
       Ok (Move { id; at })
     | "delete" ->
       let* fields = exact_object [ "op"; "id" ] json in
       let* id_raw = req_string "id" fields in
       let* id = Draft_block.Block_id.of_string id_raw in
       Ok (Delete id)
     | _ -> Error ("unknown draft op: " ^ kind))
  | _ -> Error "draft op must be a JSON object"

let save_of_author_json ~is_keeper json =
  let* fields =
    exact_object [ "target"; "expected"; "request"; "ops"; "answering" ] json
  in
  let* target_json =
    match List.assoc_opt "target" fields with
    | Some j -> Ok j
    | None -> Error "save requires target"
  in
  let* target = target_of_json target_json in
  let* expected = req_int "expected" fields in
  let* request_raw = req_string "request" fields in
  let* request = Draft_block.Draft_request_id.of_string request_raw in
  let* ops_json =
    match List.assoc_opt "ops" fields with
    | Some (`List items) -> Ok items
    | _ -> Error "save ops must be an array"
  in
  let* ops = list_map_result (op_of_author_json ~is_keeper) ops_json in
  let* answering = opt_string "answering" fields in
  let* () =
    match answering with
    | None -> Ok ()
    | Some tid ->
      if Result.is_ok (Draft_block.Draft_request_id.of_string tid) then Ok ()
      else Error "answering must be a canonical lowercase UUIDv7"
  in
  Ok { target; expected; request; ops; answering }

let save_fingerprint ~actor (save : save) =
  let payload =
    `Assoc
      [ "actor", `String actor
      ; "target", target_to_json save.target
      ; "expected", `Int save.expected
      ; "ops", `List (List.map op_to_json save.ops)
      ; "answering",
        (match save.answering with None -> `Null | Some s -> `String s)
      ]
  in
  Agent_core_sha256.(digest_string (Yojson.Safe.to_string payload) |> to_hex)

let structure_problem_to_string = function
  | Parent_not_toggle -> "parent_not_toggle"
  | Has_children -> "has_children"
  | Cycle -> "cycle"

let invalid_to_string = function
  | Empty_batch -> "save batch must contain at least one operation"
  | Unknown_block id ->
    "unknown block id: " ^ Draft_block.Block_id.to_string id
  | Expected_ahead -> "expected revision is out of range for this draft"
  | Id_taken id ->
    "block id is already used in this draft: " ^ Draft_block.Block_id.to_string id
  | Attachment_unreadable att ->
    "attachment is unreadable or absent: "
    ^ Draft_block.Attachment_id.to_string att
  | Unknown_thread id -> "unknown discussion thread: " ^ id
  | Request_reused -> "request id was already used for a different save batch"

let invalid_to_json = function
  | Empty_batch -> `Assoc [ "reason", `String "empty_batch" ]
  | Unknown_block id ->
    `Assoc
      [ "reason", `String "unknown_block"
      ; "block", `String (Draft_block.Block_id.to_string id)
      ]
  | Expected_ahead -> `Assoc [ "reason", `String "expected_ahead" ]
  | Id_taken id ->
    `Assoc
      [ "reason", `String "id_taken"
      ; "block", `String (Draft_block.Block_id.to_string id)
      ]
  | Attachment_unreadable att ->
    `Assoc
      [ "reason", `String "attachment_unreadable"
      ; "attachment", `String (Draft_block.Attachment_id.to_string att)
      ]
  | Unknown_thread tid ->
    `Assoc [ "reason", `String "unknown_thread"; "thread_id", `String tid ]
  | Request_reused -> `Assoc [ "reason", `String "request_reused" ]

let conflict_reason_to_json = function
  | Overlap hunks ->
    `Assoc
      [ "kind", `String "overlap"
      ; "hunks", `List (List.map Draft_block_diff3.hunk_to_json hunks)
      ]
  | Kind_changed -> `Assoc [ "kind", `String "kind_changed" ]
  | Deleted_meanwhile -> `Assoc [ "kind", `String "deleted_meanwhile" ]
  | Changed_meanwhile -> `Assoc [ "kind", `String "changed_meanwhile" ]
  | Anchor_gone -> `Assoc [ "kind", `String "anchor_gone" ]
  | Structure problem ->
    `Assoc
      [ "kind", `String "structure"
      ; "problem", `String (structure_problem_to_string problem)
      ]

let block_conflict_to_json (c : block_conflict) =
  `Assoc
    [ "block", `String (Draft_block.Block_id.to_string c.block)
    ; "reason", conflict_reason_to_json c.reason
    ]

let storage_unavailable_message = "Shared draft storage is unavailable."

let journal_undecodable_message =
  "This document's shared draft was written in a format this server cannot \
   read. An operator must remove it before the draft can be opened again."

let save_unavailable_message = function
  | Invalid_actor -> "actor must be nonblank UTF-8"
  | Invalid_artifact_id -> "invalid artifact id"
  | Draft_missing -> "shared draft not found"
  | Body_too_large -> "draft exceeds artifact body limit"
  | Journal_undecodable _ -> journal_undecodable_message
  | Storage_failure _ -> storage_unavailable_message

let save_result_to_json = function
  | Saved { rev; blocks; merged } ->
    `Assoc
      [ "status", `String "saved"
      ; "rev", `Int rev
      ; "blocks", `List (List.map block_to_json blocks)
      ; "merged",
        `List
          (List.map (fun id -> `String (Draft_block.Block_id.to_string id)) merged)
      ]
  | Conflict { current_rev; conflicts; merged } ->
    `Assoc
      [ "status", `String "conflict"
      ; "current_rev", `Int current_rev
      ; "conflicts", `List (List.map block_conflict_to_json conflicts)
      ; "merged", `List (List.map block_to_json merged)
      ]
  | Generation_changed target ->
    `Assoc
      [ "status", `String "generation_changed"
      ; "target", target_to_json target
      ]
  | Invalid reason ->
    `Assoc
      [ "status", `String "invalid"
      ; "detail", invalid_to_json reason
      ; "message", `String (invalid_to_string reason)
      ]
  | Unavailable reason ->
    `Assoc
      [ "status", `String "unavailable"
      ; "message", `String (save_unavailable_message reason)
      ]
  | Commit_uncertain -> `Assoc [ "status", `String "commit_uncertain" ]

let delta_to_json (d : delta) =
  `Assoc
    [ "mode", `String "delta"
    ; "from_rev", `Int d.from_rev
    ; "rev", `Int d.rev
    ; "changed_blocks", `List (List.map block_to_json d.changed_blocks)
    ; "deleted_blocks",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           d.deleted_blocks)
    ; "block_order",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           d.block_order)
    ]

let export_record_to_json (r : export_record) =
  `Assoc
    [ "format", `String (Export_format.to_string r.format)
    ; "attachment", `String (Draft_block.Attachment_id.to_string r.attachment)
    ; "draft_revision", `Int r.draft_revision
    ; "actor", `String r.actor
    ; "at", `String r.at
    ]

let export_record_of_json json =
  let* fields =
    exact_object [ "format"; "attachment"; "draft_revision"; "actor"; "at" ] json
  in
  let* format_raw = req_string "format" fields in
  let* format =
    match Export_format.of_string format_raw with
    | Some f -> Ok f
    | None -> Error ("unsupported export format: " ^ format_raw)
  in
  let* attachment_raw = req_string "attachment" fields in
  let* attachment = Draft_block.Attachment_id.of_string attachment_raw in
  let* draft_revision = req_int "draft_revision" fields in
  let* () =
    if draft_revision >= 0 then Ok ()
    else Error "export draft_revision must be non-negative"
  in
  let* actor = req_string "actor" fields in
  let* at = req_string "at" fields in
  let* () = valid_nonblank "actor" actor in
  let* () = valid_nonblank "at" at in
  Ok { format; attachment; draft_revision; actor; at }

let draft_to_json (d : t) =
  `Assoc
    [ "schema", `String schema
    ; "target", target_to_json d.target
    ; "base_publication", `Int d.base_publication
    ; "base_sha256", `String d.base_sha256
    ; "rev", `Int d.rev
    ; "blocks", `List (List.map block_to_json d.blocks)
    ; "exports", `List (List.map export_record_to_json d.exports)
    ]

(* Journal entry JSON codec and replay *)

let block_id_list_to_json ids =
  `List (List.map (fun id -> `String (Draft_block.Block_id.to_string id)) ids)

let block_id_list_of_field key fields =
  match List.assoc_opt key fields with
  | Some (`List items) ->
    list_map_result
      (function
        | `String raw -> Draft_block.Block_id.of_string raw
        | _ -> Error (key ^ " must contain block id strings"))
      items
  | _ -> Error (key ^ " must be an array of block ids")

let entry_to_json = function
  | Opened { target; base_publication; base_sha256; blocks; actor; at } ->
    `Assoc
      [ "schema", `String schema
      ; "kind", `String "opened"
      ; "target", target_to_json target
      ; "base_publication", `Int base_publication
      ; "base_sha256", `String base_sha256
      ; "blocks", `List (List.map block_to_json blocks)
      ; "actor", `String actor
      ; "at", `String at
      ]
  | Saved_entry
      { rev
      ; request
      ; fingerprint
      ; actor
      ; at
      ; changed_blocks
      ; deleted_ids
      ; block_order
      ; merged_ids
      ; answering
      } ->
    `Assoc
      [ "schema", `String schema
      ; "kind", `String "saved"
      ; "rev", `Int rev
      ; "request", `String (Draft_block.Draft_request_id.to_string request)
      ; "fingerprint", `String fingerprint
      ; "actor", `String actor
      ; "at", `String at
      ; "changed_blocks", `List (List.map block_to_json changed_blocks)
      ; "deleted_ids", block_id_list_to_json deleted_ids
      ; "block_order", block_id_list_to_json block_order
      ; "merged_ids", block_id_list_to_json merged_ids
      ; "answering",
        (match answering with None -> `Null | Some s -> `String s)
      ]
  | Discussed { event; rev; changed_block } ->
    `Assoc
      [ "schema", `String schema
      ; "kind", `String "discussed"
      ; "event", Artifact_discussion.event_to_json event
      ; "rev", (match rev with None -> `Null | Some r -> `Int r)
      ; "changed_block",
        (match changed_block with None -> `Null | Some b -> block_to_json b)
      ]
  | Published { publication; base_sha256; draft_revision; actor; at } ->
    `Assoc
      [ "schema", `String schema
      ; "kind", `String "published"
      ; "publication", `Int publication
      ; "base_sha256", `String base_sha256
      ; "draft_revision", `Int draft_revision
      ; "actor", `String actor
      ; "at", `String at
      ]
  | Exported { format; attachment; draft_revision; actor; at } ->
    `Assoc
      [ "schema", `String schema
      ; "kind", `String "exported"
      ; "format", `String (Export_format.to_string format)
      ; "attachment", `String (Draft_block.Attachment_id.to_string attachment)
      ; "draft_revision", `Int draft_revision
      ; "actor", `String actor
      ; "at", `String at
      ]

let entry_to_jsonl_line entry =
  Yojson.Safe.to_string (entry_to_json entry) ^ "\n"

let entry_of_json json =
  match json with
  | `Assoc fields ->
    let* schema_val = req_string "schema" fields in
    if not (String.equal schema_val schema) then
      Error ("unsupported draft journal schema: " ^ schema_val)
    else
      let* kind = req_string "kind" fields in
      (match kind with
       | "opened" ->
         let* fields =
           exact_object
             [ "schema"
             ; "kind"
             ; "target"
             ; "base_publication"
             ; "base_sha256"
             ; "blocks"
             ; "actor"
             ; "at"
             ]
             json
         in
         let* target_json =
           match List.assoc_opt "target" fields with
           | Some j -> Ok j
           | None -> Error "opened entry requires target"
         in
         let* target = target_of_json target_json in
         let* base_publication = req_int "base_publication" fields in
         let* () =
           if base_publication >= 1 then Ok ()
           else Error "base_publication must be positive"
         in
         let* base_sha256 = req_string "base_sha256" fields in
         let* () =
           if Attachment_store.is_valid_sha256 base_sha256 then Ok ()
           else Error "base_sha256 must be 64 lowercase hex"
         in
         let* blocks_json =
           match List.assoc_opt "blocks" fields with
           | Some (`List items) -> Ok items
           | _ -> Error "opened blocks must be an array"
         in
         let* blocks = list_map_result block_of_json blocks_json in
         let* actor = req_string "actor" fields in
         let* at = req_string "at" fields in
         let* () = valid_nonblank "actor" actor in
         let* () = valid_nonblank "at" at in
         Ok (Opened { target; base_publication; base_sha256; blocks; actor; at })
       | "saved" ->
         let* fields =
           exact_object
             [ "schema"
             ; "kind"
             ; "rev"
             ; "request"
             ; "fingerprint"
             ; "actor"
             ; "at"
             ; "changed_blocks"
             ; "deleted_ids"
             ; "block_order"
             ; "merged_ids"
             ; "answering"
             ]
             json
         in
         let* rev = req_int "rev" fields in
         let* req_raw = req_string "request" fields in
         let* request = Draft_block.Draft_request_id.of_string req_raw in
         let* fingerprint = req_string "fingerprint" fields in
         let* () =
           if Attachment_store.is_valid_sha256 fingerprint then Ok ()
           else Error "saved fingerprint must be 64 lowercase hex"
         in
         let* actor = req_string "actor" fields in
         let* at = req_string "at" fields in
         let* () = valid_nonblank "actor" actor in
         let* () = valid_nonblank "at" at in
         let* changed_json =
           match List.assoc_opt "changed_blocks" fields with
           | Some (`List items) -> Ok items
           | _ -> Error "changed_blocks must be an array"
         in
         let* changed_blocks = list_map_result block_of_json changed_json in
         let* deleted_ids = block_id_list_of_field "deleted_ids" fields in
         let* block_order = block_id_list_of_field "block_order" fields in
         let* merged_ids = block_id_list_of_field "merged_ids" fields in
         let* answering = opt_string "answering" fields in
         let* () =
           match answering with
           | None -> Ok ()
           | Some tid ->
             if Result.is_ok (Draft_block.Draft_request_id.of_string tid) then Ok ()
             else Error "saved answering must be UUIDv7"
         in
         Ok
           (Saved_entry
              { rev
              ; request
              ; fingerprint
              ; actor
              ; at
              ; changed_blocks
              ; deleted_ids
              ; block_order
              ; merged_ids
              ; answering
              })
       | "discussed" ->
         let* fields =
           exact_object [ "schema"; "kind"; "event"; "rev"; "changed_block" ] json
         in
         let* ev_json =
           match List.assoc_opt "event" fields with
           | Some j -> Ok j
           | None -> Error "discussed entry requires event"
         in
         let* event = Artifact_discussion.event_of_json ev_json in
         let* rev = opt_int "rev" fields in
         let* changed_block =
           match List.assoc_opt "changed_block" fields with
           | None | Some `Null -> Ok None
           | Some j ->
             let* b = block_of_json j in
             Ok (Some b)
         in
         Ok (Discussed { event; rev; changed_block })
       | "published" ->
         let* fields =
           exact_object
             [ "schema"
             ; "kind"
             ; "publication"
             ; "base_sha256"
             ; "draft_revision"
             ; "actor"
             ; "at"
             ]
             json
         in
         let* publication = req_int "publication" fields in
         let* base_sha256 = req_string "base_sha256" fields in
         let* () =
           if Attachment_store.is_valid_sha256 base_sha256 then Ok ()
           else Error "published base_sha256 must be 64 lowercase hex"
         in
         let* draft_revision = req_int "draft_revision" fields in
         let* actor = req_string "actor" fields in
         let* at = req_string "at" fields in
         let* () = valid_nonblank "actor" actor in
         let* () = valid_nonblank "at" at in
         Ok (Published { publication; base_sha256; draft_revision; actor; at })
       | "exported" ->
         let* fields =
           exact_object
             [ "schema"
             ; "kind"
             ; "format"
             ; "attachment"
             ; "draft_revision"
             ; "actor"
             ; "at"
             ]
             json
         in
         let* format_raw = req_string "format" fields in
         let* format =
           match Export_format.of_string format_raw with
           | Some f -> Ok f
           | None -> Error ("unsupported export format: " ^ format_raw)
         in
         let* attachment_raw = req_string "attachment" fields in
         let* attachment = Draft_block.Attachment_id.of_string attachment_raw in
         let* draft_revision = req_int "draft_revision" fields in
         let* actor = req_string "actor" fields in
         let* at = req_string "at" fields in
         let* () = valid_nonblank "actor" actor in
         let* () = valid_nonblank "at" at in
         Ok (Exported { format; attachment; draft_revision; actor; at })
       | _ -> Error ("unknown draft journal entry kind: " ^ kind))
  | _ -> Error "draft journal entry must be a JSON object"

let history_of_opened ~target ~base_publication ~base_sha256 ~blocks ~actor ~at =
  let* () = valid_target target in
  let* () =
    if base_publication >= 1 then Ok ()
    else Error "base_publication must be positive"
  in
  let* () =
    if Attachment_store.is_valid_sha256 base_sha256 then Ok ()
    else Error "base_sha256 must be 64 lowercase hex"
  in
  let* () = valid_nonblank "actor" actor in
  let* () = valid_nonblank "at" at in
  let* () =
    list_map_result valid_block_fields blocks |> Result.map (fun _ -> ())
  in
  let* _ = doc_nodes_of_blocks blocks in
  let ever_seen_ids =
    List.fold_left
      (fun acc (b : block) -> Block_id_set.add b.id acc)
      Block_id_set.empty blocks
  in
  let draft =
    { target
    ; base_publication
    ; base_sha256
    ; rev = 0
    ; blocks
    ; discussion = []
    ; exports = []
    }
  in
  Ok
    { current = draft
    ; ever_seen_ids
    ; blocks_by_rev = Int_map.singleton 0 blocks
    ; committed_requests = Request_id_map.empty
    }

let open_entry ~target ~base_publication ~base_sha256 ~blocks ~actor ~at =
  let* history =
    history_of_opened ~target ~base_publication ~base_sha256 ~blocks ~actor ~at
  in
  let entry =
    Opened { target; base_publication; base_sha256; blocks; actor; at }
  in
  Ok (entry, history)

let replay_entry history = function
  | Opened _ -> Error "unexpected second opened entry in draft journal"
  | Saved_entry
      { rev
      ; request
      ; fingerprint
      ; actor
      ; at
      ; changed_blocks
      ; deleted_ids
      ; block_order
      ; merged_ids
      ; answering
      } ->
    let cur = history.current in
    if rev <> cur.rev + 1 then
      Error
        (Printf.sprintf "non-monotonic saved revision: expected %d, got %d"
           (cur.rev + 1) rev)
    else if Request_id_map.mem request history.committed_requests then
      Error "duplicate saved request id in draft journal"
    else
      let base_map = map_of_blocks cur.blocks in
      let after_del =
        List.fold_left
          (fun acc id -> Block_id_map.remove id acc)
          base_map deleted_ids
      in
      let merged_map =
        List.fold_left
          (fun acc (b : block) -> Block_id_map.add b.id b acc)
          after_del changed_blocks
      in
      let* ordered_blocks =
        list_map_result
          (fun id ->
             match Block_id_map.find_opt id merged_map with
             | Some b -> Ok b
             | None -> Error "block_order references unknown block id")
          block_order
      in
      let* () =
        if List.length ordered_blocks = Block_id_map.cardinal merged_map then
          Ok ()
        else Error "block_order length does not match surviving blocks"
      in
      let* _ = doc_nodes_of_blocks ordered_blocks in
      let* discussion =
        match answering with
        | None -> Ok cur.discussion
        | Some thread_id ->
          let* next_disc, _ =
            Artifact_discussion.append_answered cur.discussion
              ~thread_id ~draft_revision:rev ~actor ~at
          in
          Ok next_disc
      in
      let ever_seen_ids =
        let acc =
          List.fold_left
            (fun acc (b : block) -> Block_id_set.add b.id acc)
            history.ever_seen_ids changed_blocks
        in
        List.fold_left
          (fun acc id -> Block_id_set.add id acc)
          acc deleted_ids
      in
      let recorded =
        { fingerprint; rev; saved_blocks = changed_blocks; merged_ids }
      in
      let next_draft =
        { cur with rev; blocks = ordered_blocks; discussion }
      in
      Ok
        { current = next_draft
        ; ever_seen_ids
        ; blocks_by_rev = Int_map.add rev ordered_blocks history.blocks_by_rev
        ; committed_requests =
            Request_id_map.add request recorded history.committed_requests
        }
  | Discussed { event; rev; changed_block } ->
    let cur = history.current in
    let next_discussion = cur.discussion @ [ event ] in
    let* _ = Artifact_discussion.threads next_discussion in
    (match rev, changed_block with
     | None, None ->
       Ok { history with current = { cur with discussion = next_discussion } }
     | Some next_rev, Some b ->
       if next_rev <> cur.rev + 1 then
         Error "discussed entry revision must equal rev + 1"
       else if not (List.exists (fun (x : block) -> Draft_block.Block_id.equal x.id b.id) cur.blocks) then
         Error "discussed changed_block references missing block"
       else
         let blocks = replace_block_in cur.blocks b in
         let* _ = doc_nodes_of_blocks blocks in
         let next_draft =
           { cur with rev = next_rev; blocks; discussion = next_discussion }
         in
         Ok
           { history with
             current = next_draft
           ; blocks_by_rev = Int_map.add next_rev blocks history.blocks_by_rev
           }
     | Some _, None | None, Some _ ->
       Error "discussed entry must set rev and changed_block together")
  | Published { publication; base_sha256; draft_revision; actor = _; at = _ } ->
    let cur = history.current in
    if publication <= cur.base_publication then
      Error "published entry must advance base_publication"
    else if draft_revision < 0 || draft_revision > cur.rev then
      Error "published entry draft_revision out of range"
    else
      Ok
        { history with
          current =
            { cur with base_publication = publication; base_sha256 }
        }
  | Exported { format; attachment; draft_revision; actor; at } ->
    let cur = history.current in
    if draft_revision < 0 || draft_revision > cur.rev then
      Error "exported entry draft_revision out of range"
    else
      let record = { format; attachment; draft_revision; actor; at } in
      Ok
        { history with
          current = { cur with exports = cur.exports @ [ record ] }
        }

let fold_jsonl bytes =
  if not (String.is_valid_utf_8 bytes) then Error "draft journal is not UTF-8"
  else if bytes = "" then Error "draft journal is empty"
  else if bytes.[String.length bytes - 1] <> '\n' then
    Error "draft journal has an incomplete trailing line"
  else
    let lines =
      String.split_on_char '\n' bytes
      |> List.filter (fun line -> line <> "")
    in
    match lines with
    | [] -> Error "draft journal has no entries"
    | first :: rest ->
      let decode_line line_no line =
        match Yojson.Safe.from_string line with
        | exception Yojson.Json_error msg ->
          Error (Printf.sprintf "line %d: invalid JSON: %s" line_no msg)
        | json ->
          entry_of_json json
          |> Result.map_error (fun msg ->
            Printf.sprintf "line %d: %s" line_no msg)
      in
      let* first_entry = decode_line 1 first in
      let* init_history =
        match first_entry with
        | Opened
            { target; base_publication; base_sha256; blocks; actor; at } ->
          history_of_opened
            ~target ~base_publication ~base_sha256 ~blocks ~actor ~at
        | Saved_entry _ | Discussed _ | Published _ | Exported _ ->
          Error "line 1: draft journal must start with an opened entry"
      in
      let rec loop line_no history = function
        | [] -> Ok history
        | line :: tl ->
          let* entry = decode_line line_no line in
          let* next =
            replay_entry history entry
            |> Result.map_error (fun msg ->
              Printf.sprintf "line %d: %s" line_no msg)
          in
          loop (line_no + 1) next tl
      in
      loop 2 init_history rest

(* Save batch execution with 3-way merge & partial-conflict merged carry-over *)

let apply_save history ~actor ~at (save : save) =
  let cur = history.current in
  if not (equal_target save.target cur.target) then
    `Return (Generation_changed cur.target)
  else
    let fingerprint = save_fingerprint ~actor save in
    match Request_id_map.find_opt save.request history.committed_requests with
    | Some recorded ->
      if String.equal recorded.fingerprint fingerprint then
        `Return
          (Saved
             { rev = recorded.rev
             ; blocks = recorded.saved_blocks
             ; merged = recorded.merged_ids
             })
      else `Return (Invalid Request_reused)
    | None ->
      if save.ops = [] then `Return (Invalid Empty_batch)
      else if save.expected < 0 || save.expected > cur.rev then
        `Return (Invalid Expected_ahead)
      else
        let answering_check =
          match save.answering with
          | None -> Ok ()
          | Some tid ->
            Artifact_discussion.check_thread_exists cur.discussion tid
            |> Result.map_error (fun _ -> Unknown_thread tid)
        in
        (match answering_check with
         | Error inv -> `Return (Invalid inv)
         | Ok () ->
           let initial_map = map_of_blocks cur.blocks in
           let base_map =
             match blocks_at_rev history save.expected with
             | Some bs -> map_of_blocks bs
             | None -> Block_id_map.empty
           in
           let new_rev = cur.rev + 1 in
           let check_position ~target_block ~blocks ~seen (pos : position) =
             let* () =
               match pos.parent with
               | None -> Ok ()
               | Some p ->
                 (match List.find_opt (fun (b : block) -> Draft_block.Block_id.equal b.id p) blocks with
                  | Some pb ->
                    if is_toggle_body pb.body then Ok ()
                    else
                      Error
                        (`Conflict
                           { block = target_block
                           ; reason = Structure Parent_not_toggle
                           })
                  | None ->
                    if Block_id_set.mem p seen then
                      Error
                        (`Conflict
                           { block = target_block; reason = Anchor_gone })
                    else Error (`Invalid (Unknown_block p)))
             in
             match pos.after with
             | None -> Ok ()
             | Some a ->
               (match List.find_opt (fun (b : block) -> Draft_block.Block_id.equal b.id a) blocks with
                | Some ab ->
                  if equal_block_id_opt ab.parent pos.parent then Ok ()
                  else
                    Error
                      (`Conflict
                         { block = target_block; reason = Anchor_gone })
                | None ->
                  if Block_id_set.mem a seen then
                    Error
                      (`Conflict
                         { block = target_block; reason = Anchor_gone })
                  else Error (`Invalid (Unknown_block a)))
           in
           let rec step blocks seen touched_ids deleted_ids conflicts merged_blocks = function
             | [] ->
               if conflicts <> [] then
                 `Return
                   (Conflict
                      { current_rev = cur.rev
                      ; conflicts = List.rev conflicts
                      ; merged = List.rev merged_blocks
                      })
               else
                 let changed_blocks =
                   List.filter
                     (fun (b : block) -> Block_id_set.mem b.id touched_ids)
                     blocks
                 in
                 let block_order =
                   List.map (fun (b : block) -> b.id) blocks
                 in
                 let merged_ids =
                   List.rev_map (fun (b : block) -> b.id) merged_blocks
                 in
                 let entry =
                   Saved_entry
                     { rev = new_rev
                     ; request = save.request
                     ; fingerprint
                     ; actor
                     ; at
                     ; changed_blocks
                     ; deleted_ids = List.rev deleted_ids
                     ; block_order
                     ; merged_ids
                     ; answering = save.answering
                     }
                 in
                 (match replay_entry history entry with
                  | Ok next_history ->
                    `Commit
                      ( entry
                      , next_history
                      , Saved
                          { rev = new_rev
                          ; blocks = changed_blocks
                          ; merged = merged_ids
                          } )
                  | Error msg -> `Return (Unavailable (Storage_failure msg)))
             | op :: rest ->
               (match op with
                | Insert { id; at = pos; body } ->
                  if Block_id_set.mem id seen then
                    `Return (Invalid (Id_taken id))
                  else
                    (match check_position ~target_block:id ~blocks ~seen pos with
                     | Error (`Invalid inv) -> `Return (Invalid inv)
                     | Error (`Conflict c) ->
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     | Ok () ->
                       let b =
                         { id
                         ; parent = pos.parent
                         ; body
                         ; rev = new_rev
                         ; edited_by = actor
                         ; edited_at = at
                         }
                       in
                       let blocks =
                         insert_subtree_at ~blocks ~at:pos [ b ]
                       in
                       step blocks (Block_id_set.add id seen)
                         (Block_id_set.add id touched_ids)
                         deleted_ids conflicts merged_blocks rest)
                | Update { id; body } ->
                  (match
                     List.find_opt
                       (fun (b : block) -> Draft_block.Block_id.equal b.id id)
                       blocks
                   with
                   | None ->
                     if Block_id_set.mem id seen then
                       let c = { block = id; reason = Deleted_meanwhile } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else `Return (Invalid (Unknown_block id))
                   | Some current_b ->
                     let orig_opt = Block_id_map.find_opt id initial_map in
                     let needs_merge =
                       match orig_opt with
                       | Some orig -> orig.rev > save.expected
                       | None -> false
                     in
                     let resolved =
                       if not needs_merge then Ok (body, false)
                       else
                         match Block_id_map.find_opt id base_map with
                         | None ->
                           Error { block = id; reason = Changed_meanwhile }
                         | Some base_b ->
                           (match
                              Draft_block_diff3.merge_body
                                ~base:base_b.body
                                ~ours:body
                                ~theirs:current_b.body
                            with
                            | Draft_block_diff3.Merged merged_body ->
                              Ok (merged_body, true)
                            | Draft_block_diff3.Overlap hunks ->
                              Error { block = id; reason = Overlap hunks }
                            | Draft_block_diff3.Kind_changed ->
                              Error { block = id; reason = Kind_changed })
                     in
                     (match resolved with
                      | Error c ->
                        step blocks seen touched_ids deleted_ids
                          (c :: conflicts) merged_blocks rest
                      | Ok (final_body, was_merged) ->
                        if not (is_toggle_body final_body)
                           && has_children_in ~blocks id
                        then
                          let c =
                            { block = id; reason = Structure Has_children }
                          in
                          step blocks seen touched_ids deleted_ids
                            (c :: conflicts) merged_blocks rest
                        else
                          let updated =
                            { current_b with
                              body = final_body
                            ; rev = new_rev
                            ; edited_by = actor
                            ; edited_at = at
                            }
                          in
                          let blocks = replace_block_in blocks updated in
                          let merged_blocks =
                            if was_merged then
                              { updated with rev = cur.rev } :: merged_blocks
                            else merged_blocks
                          in
                          step blocks seen
                            (Block_id_set.add id touched_ids)
                            deleted_ids conflicts merged_blocks rest))
                | Move { id; at = pos } ->
                  (match
                     List.find_opt
                       (fun (b : block) -> Draft_block.Block_id.equal b.id id)
                       blocks
                   with
                   | None ->
                     if Block_id_set.mem id seen then
                       let c = { block = id; reason = Deleted_meanwhile } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else `Return (Invalid (Unknown_block id))
                   | Some _ ->
                     let concurrently_changed =
                       match Block_id_map.find_opt id initial_map with
                       | Some orig -> orig.rev > save.expected
                       | None -> false
                     in
                     if concurrently_changed then
                       let c = { block = id; reason = Changed_meanwhile } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else
                     let has_cycle =
                       (match pos.parent with
                        | Some p -> is_self_or_descendant ~blocks ~ancestor:id p
                        | None -> false)
                       ||
                       (match pos.after with
                        | Some a -> is_self_or_descendant ~blocks ~ancestor:id a
                        | None -> false)
                     in
                     if has_cycle then
                       let c = { block = id; reason = Structure Cycle } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else
                       let sub, remaining = extract_subtree blocks id in
                       (match check_position ~target_block:id ~blocks:remaining ~seen pos with
                        | Error (`Invalid inv) -> `Return (Invalid inv)
                        | Error (`Conflict c) ->
                          step blocks seen touched_ids deleted_ids
                            (c :: conflicts) merged_blocks rest
                        | Ok () ->
                          let updated_sub =
                            List.map
                              (fun (b : block) ->
                                 if Draft_block.Block_id.equal b.id id then
                                   { b with
                                     parent = pos.parent
                                   ; rev = new_rev
                                   ; edited_by = actor
                                   ; edited_at = at
                                   }
                                 else b)
                              sub
                          in
                          let blocks =
                            insert_subtree_at ~blocks:remaining ~at:pos updated_sub
                          in
                          step blocks seen
                            (Block_id_set.add id touched_ids)
                            deleted_ids conflicts merged_blocks rest))
                | Delete id ->
                  (match
                     List.find_opt
                       (fun (b : block) -> Draft_block.Block_id.equal b.id id)
                       blocks
                   with
                   | None ->
                     if Block_id_set.mem id seen then
                       let c = { block = id; reason = Deleted_meanwhile } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else `Return (Invalid (Unknown_block id))
                   | Some _ ->
                     let concurrently_changed =
                       match Block_id_map.find_opt id initial_map with
                       | Some orig -> orig.rev > save.expected
                       | None -> false
                     in
                     if concurrently_changed then
                       let c = { block = id; reason = Changed_meanwhile } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else if has_children_in ~blocks id then
                       let c = { block = id; reason = Structure Has_children } in
                       step blocks seen touched_ids deleted_ids
                         (c :: conflicts) merged_blocks rest
                     else
                       let blocks =
                         List.filter
                           (fun (b : block) ->
                              not (Draft_block.Block_id.equal b.id id))
                           blocks
                       in
                       step blocks seen
                         (Block_id_set.remove id touched_ids)
                         (id :: deleted_ids) conflicts merged_blocks rest))
           in
           step cur.blocks history.ever_seen_ids Block_id_set.empty [] [] [] save.ops)

let apply_discussion history ~actor ~at ~mentions ?updated_block request =
  let cur = history.current in
  let rev, changed_block, applied_revision =
    match updated_block with
    | None -> None, None, None
    | Some b ->
      let next_rev = cur.rev + 1 in
      Some next_rev, Some { b with rev = next_rev; edited_by = actor; edited_at = at }, Some next_rev
  in
  let* _, event =
    Artifact_discussion.append_command cur.discussion
      ~actor ~at ~mentions ~applied_revision request
  in
  let entry = Discussed { event; rev; changed_block } in
  let* next_history = replay_entry history entry in
  Ok (entry, next_history, event)

let apply_published history ~publication ~base_sha256 ~draft_revision ~actor ~at =
  let entry =
    Published { publication; base_sha256; draft_revision; actor; at }
  in
  let* next_history = replay_entry history entry in
  Ok (entry, next_history)

let apply_exported history ~format ~attachment ~draft_revision ~actor ~at =
  let* () = valid_nonblank "actor" actor in
  let* () = valid_nonblank "at" at in
  let entry = Exported { format; attachment; draft_revision; actor; at } in
  let* next_history = replay_entry history entry in
  Ok (entry, next_history)
