module Draft = Artifact_draft
module Store = Artifact_draft_store
module Discussion = Artifact_discussion
module Discovery = Keeper_artifact_discovery

open Result.Syntax

type command =
  | Find of Discovery.query
  | Published of string
  | Open of { artifact_id : string; revision : int }
  | Read of
      { target : Draft.target
      ; blocks : Draft_block.Block_id.t list option
      ; since : int option
      }
  | Edit of Draft.save
  | Discuss of { target : Draft.target; request : Discussion.request }
  | Publish of
      { target : Draft.target
      ; draft_revision : int
      ; title : string option
      ; summary : string option
      ; task_id : Published_artifact.link_update
      ; goal_id : Published_artifact.link_update
      }

let exact_fields allowed json =
  Json_decode_fields.Typed.exact_object_fields ~context:"keeper_artifact_draft arguments" ~allowed json
  |> Result.map_error Json_decode_fields.decode_error_to_string

let safe_int ~min key fields =
  match List.assoc_opt key fields with
  | Some (`Int n) when n >= min && Int64.of_int n <= 9_007_199_254_740_991L ->
    Ok n
  | _ -> Error (Printf.sprintf "%s must be an integer >= %d" key min)

let opt_safe_int ~min key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) when n >= min && Int64.of_int n <= 9_007_199_254_740_991L ->
    Ok (Some n)
  | Some _ -> Error (Printf.sprintf "%s must be an integer >= %d" key min)

let opt_nonblank key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Some s)
  | Some _ -> Error (key ^ " must be a nonblank UTF-8 string")

let parse_link_update key fields =
  match List.assoc_opt key fields with
  | None -> Ok Published_artifact.Unspecified
  | Some `Null -> Ok Published_artifact.Clear
  | Some (`String s) when String.trim s <> "" && String.is_valid_utf_8 s ->
    Ok (Published_artifact.Set s)
  | Some _ -> Error (key ^ " must be null or a nonblank UTF-8 string")

let req_target fields =
  match List.assoc_opt "target" fields with
  | Some j -> Draft.target_of_json j
  | None -> Error "target is required"

let list_map_result f xs =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | x :: rest ->
      let* y = f x in
      loop (y :: acc) rest
  in
  loop [] xs

module Action = struct
  type t = Find | Published | Open | Read | Edit | Discuss | Publish

  let of_json json =
    let action =
      match json with
      | `Assoc fields -> List.assoc_opt "action" fields
      | _ -> None
    in
    match action with
    | Some (`String "find") -> Ok Find
    | Some (`String "published") -> Ok Published
    | Some (`String "open") -> Ok Open
    | Some (`String "read") -> Ok Read
    | Some (`String "edit") -> Ok Edit
    | Some (`String "discuss") -> Ok Discuss
    | Some (`String "publish") -> Ok Publish
    | Some (`String other) ->
      Error ("unknown keeper_artifact_draft action: " ^ other)
    | Some _ | None ->
      Error
        "action must be one of find, published, open, read, edit, discuss, publish"
end

let parse ~is_keeper json =
  let* action = Action.of_json json in
  match action with
  | Action.Find ->
    let* query = Discovery.query_of_json json in
    Ok (Find query)
  | Action.Published ->
    let* id = Discovery.published_id_of_json json in
    Ok (Published id)
  | Action.Open ->
    let* fields = exact_fields [ "action"; "artifact_id"; "revision" ] json in
    let* artifact_id =
      match List.assoc_opt "artifact_id" fields with
      | Some (`String id) when Published_artifact.valid_id id -> Ok id
      | _ -> Error ("open requires artifact_id; " ^ Published_artifact.invalid_id_message)
    in
    let* revision = safe_int ~min:1 "revision" fields in
    Ok (Open { artifact_id; revision })
  | Action.Read ->
    let* fields =
      exact_fields [ "action"; "target"; "blocks"; "since" ] json
    in
    let* target = req_target fields in
    let* blocks =
      match List.assoc_opt "blocks" fields with
      | None | Some `Null -> Ok None
      | Some (`List items) ->
        let* ids =
          list_map_result
            (function
              | `String raw -> Draft_block.Block_id.of_string raw
              | _ -> Error "blocks must contain block id strings")
            items
        in
        Ok (Some ids)
      | Some _ -> Error "blocks must be an array of block ids"
    in
    let* since = opt_safe_int ~min:0 "since" fields in
    Ok (Read { target; blocks; since })
  | Action.Edit ->
    let* fields =
      exact_fields
        [ "action"; "target"; "expected"; "request"; "ops"; "answering" ]
        json
    in
    let save_fields =
      List.filter (fun (k, _) -> not (String.equal k "action")) fields
    in
    let* save = Draft.save_of_author_json ~is_keeper (`Assoc save_fields) in
    Ok (Edit save)
  | Action.Discuss ->
    let* fields =
      exact_fields [ "action"; "target"; "discussion_request" ] json
    in
    let* target = req_target fields in
    let* req_json =
      match List.assoc_opt "discussion_request" fields with
      | Some j -> Ok j
      | None -> Error "discuss requires discussion_request"
    in
    let* request = Discussion.request_of_author_json ~is_keeper req_json in
    Ok (Discuss { target; request })
  | Action.Publish ->
    let* fields =
      exact_fields
        [ "action"
        ; "target"
        ; "draft_revision"
        ; "title"
        ; "summary"
        ; "task_id"
        ; "goal_id"
        ]
        json
    in
    let* target = req_target fields in
    let* draft_revision = safe_int ~min:0 "draft_revision" fields in
    let* title = opt_nonblank "title" fields in
    let* summary = opt_nonblank "summary" fields in
    let* task_id = parse_link_update "task_id" fields in
    let* goal_id = parse_link_update "goal_id" fields in
    Ok (Publish { target; draft_revision; title; summary; task_id; goal_id })

let fail class_ message =
  Keeper_tool_execution.failure ~class_
    ~effect_disposition:Tool_result.Proven_pre_effect message

let fail_data ~class_ ~effect_disposition ~message data =
  Keeper_tool_execution.failure_data ~class_ ~effect_disposition ~message data

let thread_view_to_json ?(mention_statuses = []) (tv : Store.thread_view) =
  Discussion.thread_to_json ~anchor_state:tv.anchor_state ~mention_statuses tv.thread

let full_view_json ?(mention_statuses = []) (view : Store.full_view) =
  `Assoc
    [ "mode", `String "full"
    ; "target", Draft.target_to_json view.draft.target
    ; "base_publication", `Int view.draft.base_publication
    ; "base_sha256", `String view.draft.base_sha256
    ; "rev", `Int view.draft.rev
    ; "blocks", `List (List.map Draft.block_to_json view.blocks)
    ; "content", `String view.content
    ; "threads", `List (List.map (thread_view_to_json ~mention_statuses) view.threads)
    ; "next_request_id", `String (Random_id.uuid_v7 ())
    ]

let delta_view_json ?(mention_statuses = []) (view : Store.delta_view) =
  `Assoc
    [ "mode", `String "delta"
    ; "target", Draft.target_to_json view.target
    ; "base_publication", `Int view.base_publication
    ; "base_sha256", `String view.base_sha256
    ; "from_rev", `Int view.delta.from_rev
    ; "rev", `Int view.delta.rev
    ; "changed_blocks", `List (List.map Draft.block_to_json view.delta.changed_blocks)
    ; "deleted_blocks",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           view.delta.deleted_blocks)
    ; "block_order",
      `List
        (List.map
           (fun id -> `String (Draft_block.Block_id.to_string id))
           view.delta.block_order)
    ; "threads", `List (List.map (thread_view_to_json ~mention_statuses) view.threads)
    ; "next_request_id", `String (Random_id.uuid_v7 ())
    ]

let ok_result ~base_path start_time data =
  let result =
    Tool_result.make_ok ~tool_name:"keeper_artifact_draft" ~start_time ~data ()
  in
  match
    Tool_bridge.attach_artifact_manifest
      ~projection:Tool_output.Inline_with_reference
      ~base_path
      result
  with
  | Ok result -> Keeper_tool_execution.of_tool_result result
  | Error _ ->
    fail_data
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Proven_post_effect
      ~message:
        "The draft operation completed, but its result manifest could not be stored. Read the current draft before retrying."
      data

let refused_artifact_error = function
  | Published_artifact_store.Invalid msg -> fail Tool_result.Policy_rejection msg
  | Published_artifact_store.Missing | Published_artifact_store.Conflict _ as err ->
    fail Tool_result.Workflow_rejection
      (Published_artifact_store.error_message err)
  | Published_artifact_store.Unavailable _ as err ->
    fail Tool_result.Runtime_failure (Published_artifact_store.public_error_message err)
  | Published_artifact_store.Commit_uncertain { id; revision; message = _ } as err ->
    fail_data
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      ~message:(Published_artifact_store.public_error_message err)
      (`Assoc [ "artifact_id", `String id; "revision", `Int revision ])

(* An undecodable journal keeps its own wording: retrying the call does not
   change it, and an operator has to remove the journal. *)
let refused_store_unavailable = function
  | Store.Journal_undecodable _ ->
    fail Tool_result.Runtime_failure Draft.journal_undecodable_message
  | Store.Fs_read _ | Store.Journal_admission _ | Store.Journal_tx _
  | Store.Attachment_read _ | Store.Store_io _ ->
    fail Tool_result.Runtime_failure Draft.storage_unavailable_message

let refused_open = function
  | Store.Open_invalid msg -> fail Tool_result.Policy_rejection msg
  | Store.Html_publication ->
    fail Tool_result.Workflow_rejection
      (Store.open_error_message Store.Html_publication)
  | Store.Open_publication_moved { latest } as err ->
    fail_data
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~message:(Store.open_error_message err)
      (`Assoc
         [ "status", `String "publication_moved"
         ; "latest", `Int latest
         ])
  | Store.Unsupported_markdown { line; structure } as err ->
    fail_data
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~message:(Store.open_error_message err)
      (`Assoc
         [ "reason", `String "unsupported_markdown"
         ; "line", `Int line
         ; "structure",
           `String (Draft_block_markdown.unsupported_structure_to_string structure)
         ])
  | Store.Open_parse_error _ as err ->
    fail Tool_result.Workflow_rejection (Store.open_error_message err)
  | Store.Open_artifact_error err -> refused_artifact_error err
  | Store.Open_unavailable err -> refused_store_unavailable err
  | Store.Open_commit_uncertain ->
    fail_data
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      ~message:(Store.open_error_message Store.Open_commit_uncertain)
      (`Assoc [ "status", `String "commit_uncertain" ])

let refused_read = function
  | Store.Read_invalid msg -> fail Tool_result.Policy_rejection msg
  | Store.Read_missing ->
    fail Tool_result.Workflow_rejection (Store.read_error_message Store.Read_missing)
  | Store.Read_generation_changed target as err ->
    fail_data
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~message:(Store.read_error_message err)
      (`Assoc
         [ "status", `String "generation_changed"
         ; "target", Draft.target_to_json target
         ])
  | Store.Read_unavailable err -> refused_store_unavailable err

let refused_discuss = function
  | Store.Discuss_invalid msg -> fail Tool_result.Policy_rejection msg
  | Store.Discuss_missing ->
    fail Tool_result.Workflow_rejection
      (Store.discuss_error_message Store.Discuss_missing)
  | Store.Discuss_generation_changed target as err ->
    fail_data
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~message:(Store.discuss_error_message err)
      (`Assoc
         [ "status", `String "generation_changed"
         ; "target", Draft.target_to_json target
         ])
  | Store.Discuss_conflict msg -> fail Tool_result.Workflow_rejection msg
  | Store.Discuss_proposal_parse_error _ as err ->
    fail Tool_result.Workflow_rejection (Store.discuss_error_message err)
  | Store.Discuss_anchor_unavailable state as err ->
    fail_data
      ~class_:Tool_result.Workflow_rejection
      ~effect_disposition:Tool_result.Proven_pre_effect
      ~message:(Store.discuss_error_message err)
      (`Assoc [ "anchor_state", Discussion.anchor_state_to_json state ])
  | Store.Discuss_unavailable err -> refused_store_unavailable err
  | Store.Discuss_commit_uncertain ->
    fail_data
      ~class_:Tool_result.Runtime_failure
      ~effect_disposition:Tool_result.Effect_outcome_unknown
      ~message:(Store.discuss_error_message Store.Discuss_commit_uncertain)
      (`Assoc [ "status", `String "commit_uncertain" ])

let handle ?is_keeper ~base_path ~public_base ~keeper ~args () =
  let start_time = Tool_timing.start () in
  let keeper_pred =
    match is_keeper with
    | Some pred -> pred
    | None -> Store.is_known_keeper ~base_path
  in
  match parse ~is_keeper:keeper_pred args with
  | Error message -> fail Tool_result.Policy_rejection message
  | Ok command ->
    (match command with
     | Find query -> Discovery.find ~base_path ~public_base query
     | Published id -> Discovery.published ~base_path ~public_base ~id
     | Open { artifact_id; revision } ->
       (match
          Store.open_draft ~is_keeper:keeper_pred ~base_path ~actor:keeper
            ~artifact_id ~revision ()
        with
        | Error err -> refused_open err
        | Ok view ->
          Eio.Cancel.protect (fun () ->
            ok_result ~base_path start_time (full_view_json view)))
     | Read { target; blocks; since } ->
       (match
          Store.read ~require_generation:target.generation
            ~since_generation:target.generation ?since ?blocks
            ~base_path ~artifact_id:target.artifact_id ()
        with
        | Error err -> refused_read err
        | Ok (Store.Full view) ->
          Eio.Cancel.protect (fun () ->
            ok_result ~base_path start_time (full_view_json view))
        | Ok (Store.Delta view) ->
          Eio.Cancel.protect (fun () ->
            ok_result ~base_path start_time (delta_view_json view)))
     | Edit save ->
       (match Store.save ~actor_is_keeper:true ~base_path ~actor:keeper save with
        | Draft.Saved _ as res ->
          Eio.Cancel.protect (fun () ->
            let payload =
              match Draft.save_result_to_json res with
              | `Assoc fields ->
                `Assoc
                  (("next_request_id", `String (Random_id.uuid_v7 ())) :: fields)
              | other -> other
            in
            ok_result ~base_path start_time payload)
        | Draft.Conflict _ as res ->
          fail_data
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            ~message:
              "Some blocks conflicted with concurrent edits. Preserve returned merged blocks, resolve conflicts, advance expected to current_rev, and retry with a new request id."
            (Draft.save_result_to_json res)
        | Draft.Generation_changed _ as res ->
          fail_data
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            ~message:"shared draft generation changed; reopen the document"
            (Draft.save_result_to_json res)
        | Draft.Invalid reason ->
          fail Tool_result.Policy_rejection (Draft.invalid_to_string reason)
        | Draft.Unavailable reason ->
          fail Tool_result.Runtime_failure (Draft.save_unavailable_message reason)
        | Draft.Commit_uncertain ->
          fail_data
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Effect_outcome_unknown
            ~message:
              "The draft save may have committed. Read the current draft or replay the exact request id before retrying."
            (Draft.save_result_to_json Draft.Commit_uncertain))
     | Discuss { target; request } ->
       (match
          Store.discuss ~is_keeper:keeper_pred ~actor_is_keeper:true
            ~base_path ~actor:keeper ~target request
        with
        | Error err -> refused_discuss err
        | Ok { view; event; replayed } ->
          Eio.Cancel.protect (fun () ->
            let config = Workspace.default_config base_path in
            let deliveries =
              try
                Store.dispatch_discussion_mentions ~config
                  ~artifact_id:target.artifact_id ~threads:view.threads ~event
              with
              | Eio.Cancel.Cancelled _ as exn -> raise exn
              | exn ->
                Log.Misc.warn
                  "keeper_artifact_draft mention dispatch failed artifact=%s: %s"
                  target.artifact_id (Printexc.to_string exn);
                []
            in
            let delivery_json =
              List.map
                (fun ((m : Discussion.mention_receipt), status) ->
                   `Assoc
                     [ "keeper", `String (Keeper_id.Keeper_name.to_string m.keeper)
                     ; "request_id", `String m.request_id
                     ; "delivery", Store.mention_delivery_status_to_json status
                     ])
                deliveries
            in
            let mention_statuses =
              List.map
                (fun ((m : Discussion.mention_receipt), status) ->
                   m.request_id, Store.mention_delivery_status_to_json status)
                deliveries
            in
            let payload =
              match full_view_json ~mention_statuses view with
              | `Assoc fields ->
                `Assoc
                  (("event", Discussion.event_to_json event)
                   :: ("replayed", `Bool replayed)
                   :: ("mention_deliveries", `List delivery_json)
                   :: fields)
              | other -> other
            in
            ok_result ~base_path start_time payload))
     | Publish { target; draft_revision; title; summary; task_id; goal_id } ->
       (match
          Store.publish ~base_path ~actor:keeper ~target ~draft_revision
            ?title ?summary ~task_id ~goal_id ()
        with
        | Store.Published { publication; draft; already_current } ->
          Eio.Cancel.protect (fun () ->
            ok_result ~base_path start_time
              (`Assoc
                 ([ "status", `String "published"
                  ; "already_current", `Bool already_current
                  ; "artifact",
                    Published_artifact.summary_to_json
                      ~id:draft.target.artifact_id publication
                  ; "target", Draft.target_to_json draft.target
                  ; "base_publication", `Int draft.base_publication
                  ; "base_sha256", `String draft.base_sha256
                  ; "rev", `Int draft.rev
                  ; "next_request_id", `String (Random_id.uuid_v7 ())
                  ]
                  @ Published_artifact.public_link_fields ~public_base
                      ~revision:publication.Published_artifact.revision
                      draft.target.artifact_id)))
        | Store.Publication_moved { latest } ->
          fail_data
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            ~message:
              (Printf.sprintf
                 "artifact was published externally (latest revision %d); reconcile before publishing"
                 latest)
            (`Assoc
               [ "status", `String "publication_moved"
               ; "latest", `Int latest
               ])
        | Store.Base_uncertain { publication } ->
          fail_data
            ~class_:Tool_result.Runtime_failure
            ~effect_disposition:Tool_result.Effect_outcome_unknown
            ~message:
              (Printf.sprintf
                 "Publication revision %d succeeded, but updating the draft base did not complete. Retry the exact publish call to record the base idempotently."
                 publication)
            (`Assoc
               [ "status", `String "base_uncertain"
               ; "publication", `Int publication
               ])
        | Store.Publish_invalid msg -> fail Tool_result.Policy_rejection msg
        | Store.Publish_missing ->
          fail Tool_result.Workflow_rejection "shared draft not found"
        | Store.Publish_generation_changed current_target ->
          fail_data
            ~class_:Tool_result.Workflow_rejection
            ~effect_disposition:Tool_result.Proven_pre_effect
            ~message:"shared draft generation changed; reopen the document"
            (`Assoc
               [ "status", `String "generation_changed"
               ; "target", Draft.target_to_json current_target
               ])
        | Store.Publish_artifact_error err -> refused_artifact_error err
        | Store.Publish_unavailable err -> refused_store_unavailable err))
