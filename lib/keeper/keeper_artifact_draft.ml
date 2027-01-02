module Draft = Artifact_draft
module Store = Artifact_draft_store
module Discussion = Artifact_discussion
module Discovery = Keeper_artifact_discovery

open Result.Syntax

type command =
  | Find of Discovery.query
  | Published of string
  | Look of
      { artifact_id : string
      ; revision : int option
      ; screen : Document_renderer.screen
      ; first : int
      }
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
      ; recover_publication : int option
      ; title : string option
      ; summary : string option
      ; task_id : Published_artifact.link_update
      ; goal_id : Published_artifact.link_update
      }

let exact_fields allowed json =
  Json_decode_fields.object_fields ~context:"keeper_artifact_draft arguments" ~required:[] ~optional:allowed json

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

let req_target fields =
  match List.assoc_opt "target" fields with
  | Some j -> Draft.target_of_json j
  | None -> Error "target is required"

module Action = struct
  type t = Find | Published | Look | Open | Read | Edit | Discuss | Publish

  let of_json json =
    let action =
      match json with
      | `Assoc fields -> List.assoc_opt "action" fields
      | _ -> None
    in
    match action with
    | Some (`String "find") -> Ok Find
    | Some (`String "published") -> Ok Published
    | Some (`String "look") -> Ok Look
    | Some (`String "open") -> Ok Open
    | Some (`String "read") -> Ok Read
    | Some (`String "edit") -> Ok Edit
    | Some (`String "discuss") -> Ok Discuss
    | Some (`String "publish") -> Ok Publish
    | Some (`String other) ->
      Error ("unknown keeper_artifact_draft action: " ^ other)
    | Some _ | None ->
      Error
        "action must be one of find, published, look, open, read, edit, discuss, publish"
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
  | Action.Look ->
    let* fields =
      exact_fields [ "action"; "artifact_id"; "revision"; "screen"; "first_screen" ] json
    in
    let* artifact_id =
      match List.assoc_opt "artifact_id" fields with
      | Some (`String id) when Published_artifact.valid_id id -> Ok id
      | _ -> Error ("look requires artifact_id; " ^ Published_artifact.invalid_id_message)
    in
    let* revision = opt_safe_int ~min:1 "revision" fields in
    let* screen =
      let named =
        match List.assoc_opt "screen" fields with
        | Some (`String name) -> Document_renderer.screen_of_string name
        | _ -> None
      in
      Option.to_result named ~none:"look requires screen: phone, laptop or desktop"
    in
    let* first = opt_safe_int ~min:1 "first_screen" fields in
    Ok (Look { artifact_id; revision; screen; first = Option.value first ~default:1 })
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
          Masc_result_list.map
            (function
              | `String raw -> Draft_block.Block_id.of_field "blocks" raw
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
        ; "recover_publication"
        ; "title"
        ; "summary"
        ; "task_id"
        ; "goal_id"
        ]
        json
    in
    let* target = req_target fields in
    let* draft_revision = safe_int ~min:0 "draft_revision" fields in
    let* recover_publication =
      if List.mem_assoc "recover_publication" fields then
        let* revision = safe_int ~min:1 "recover_publication" fields in
        Ok (Some revision)
      else Ok None
    in
    let* title = Published_artifact.optional_text "title" fields in
    let* summary = Published_artifact.optional_text "summary" fields in
    let* task_id = Published_artifact.link_update "task_id" fields in
    let* goal_id = Published_artifact.link_update "goal_id" fields in
    Ok (Publish { target; draft_revision; recover_publication; title; summary; task_id; goal_id })

let published_document json =
  match parse ~is_keeper:(fun (_ : Keeper_id.Keeper_name.t) -> false) json with
  | Ok (Publish { target; _ }) -> Some target.artifact_id
  | Ok (Find _ | Published _ | Look _ | Open _ | Read _ | Edit _ | Discuss _) | Error (_ : string) ->
    None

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
    ; "base_sha256", `String (Agent_core_sha256.to_hex view.draft.base_sha256)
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
    ; "base_sha256", `String (Agent_core_sha256.to_hex view.base_sha256)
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

let refused_look = function
  | Document_renderer.Page_input Published_page_input.Too_large ->
    fail Tool_result.Policy_rejection
      (Printf.sprintf "The page and its pictures weigh more than %d bytes."
         Document_renderer.page_input_max_bytes)
  | Document_renderer.Page_input Published_page_input.Unreadable ->
    fail Tool_result.Runtime_failure "A picture that the page names could not be read."
  | Document_renderer.Page_export (Document_renderer.Export_refused reason) ->
    fail Tool_result.Policy_rejection
      ("The page could not be drawn: "
       ^ Yojson.Safe.to_string (Document_renderer.refusal_to_json reason))
  | Document_renderer.Page_export
      (Document_renderer.Export_unavailable Document_renderer.Image_missing) ->
    fail Tool_result.Runtime_failure
      "This host has no document renderer to draw the page with. Whoever runs MASC \
       builds it with `masc document-renderer-setup`."
  | Document_renderer.Page_export
      (Document_renderer.Export_unavailable
         (( Document_renderer.Engine_unreachable _
          | Document_renderer.Spawn_failed _
          | Document_renderer.Timed_out
          | Document_renderer.Output_invalid _
          | Document_renderer.Cancelled ) as reason)) ->
    fail Tool_result.Runtime_failure
      ("The document renderer did not draw the page: "
       ^ Yojson.Safe.to_string (Document_renderer.unavailable_to_json reason))

let formulas_to_json { Document_renderer.kept; problem_count; problems; unread } =
  let problem { Document_renderer.table; cell; written; why; gives } =
    let if_any name = function
      | None -> []
      | Some text -> [ name, `String text ]
    in
    `Assoc
      ([ "table", `String table; "cell", `String cell; "why", `String why ]
       @ if_any "formula" written
       @ if_any "gives" gives)
  in
  `Assoc
    [ "kept", `Int kept
    ; "problem_count", `Int problem_count
    ; "problems", `List (List.map problem problems)
    ; "unread", `Int unread
    ]

let faint_letters_to_json { Document_renderer.count; listed; stopped } =
  let if_any name to_json = function
    | None -> []
    | Some value -> [ name, to_json value ]
  in
  let group
        { Document_renderer.reader_colors; letters; behind; contrast; needs; screen; texts; examples }
    =
    let strings texts = `List (List.map (fun text -> `String text) texts) in
    `Assoc
      ([ "colors", strings (List.map Document_renderer.reader_colors_to_string reader_colors)
       ; "letters", `String letters
       ; "behind", `String behind
       ; "contrast", `Float contrast
       ; "needs", `Float needs
       ; "texts", `Int texts
       ; "examples", strings examples
       ]
       @ if_any "screen" (fun number -> `Int number) screen)
  in
  `Assoc
    ([ "count", `Int count; "listed", `List (List.map group listed) ]
     @ if_any "stopped" (fun reason -> `String reason) stopped)

let open_questions_to_json { Document_renderer.open_count; first_open } =
  let question { Document_renderer.label; pattern } =
    `Assoc [ "label", `String label; "pattern", `String pattern ]
  in
  `Assoc [ "count", `Int open_count; "listed", `List (List.map question first_open) ]

let look ?renderer ~base_path ~keeper ~start_time ~artifact_id ~revision ~screen ~first () =
  match
    Systhread_host.run ~label:__FUNCTION__ (fun () ->
      Published_artifact_store.read ~base_path ~id:artifact_id ~revision)
  with
  | Error error -> refused_artifact_error error
  | Ok (_, { Published_artifact.format = Markdown; _ }, _) ->
    fail Tool_result.Policy_rejection
      "look draws HTML artifacts. This one is Markdown, which the reader's page lays out."
  | Ok (_, { Published_artifact.format = (Html | Html_with_scripts) as format; revision; _ }, html)
    ->
    let page =
      { Published_page_input.html = Artifact_foundation.inject html
      ; media_refs = Published_artifact.extract_media_refs format html
      }
    in
    let may_read store meta =
      Systhread_host.run ~label:__FUNCTION__ (fun () ->
        Attachment_store.readable_by store ~readers:[ keeper ] meta)
    in
    (match
       Document_renderer.look_at_page ?runner:renderer ~base_path ~screen ~first
         ~input_tar:(fun () -> Published_page_input.tar ~may_read ~base_path page)
         ()
     with
     | Error error -> refused_look error
     | Ok
         { Document_renderer.pictures = []
         ; screens
         ; wider_by = _
         ; faint_letters = _
         ; open_questions = _
         ; formulas = _
         } ->
       fail Tool_result.Policy_rejection
         (Printf.sprintf "On a %s the page has %d screens, so it has no screen %d."
            (Document_renderer.screen_to_string screen) screens first)
     | Ok { Document_renderer.pictures; screens; wider_by; faint_letters; open_questions; formulas } ->
       let data =
         `Assoc
           ([ "artifact_id", `String artifact_id
            ; "revision", `Int revision
            ; "screen", `String (Document_renderer.screen_to_string screen)
            ; "shown", `List (List.map (fun (number, _) -> `Int number) pictures)
            ; "screens", `Int screens
            ; "wider_than_screen_px", `Int wider_by
            ; "faint_letters", faint_letters_to_json faint_letters
            ]
            @ (if open_questions.open_count = 0
               then []
               else [ "takes_any_answer", open_questions_to_json open_questions ])
            @ (match formulas with
               | None -> []
               | Some formulas -> [ "formulas", formulas_to_json formulas ]))
       in
       let picture (_, png) =
         Llm_provider.Types.image_block ~media_type:"image/png"
           ~source:(Llm_provider.Types.Base64 (Base64.encode_string png))
       in
       Tool_result.make_ok ~tool_name:"keeper_artifact_draft" ~start_time ~data
         ~content_blocks:
           (Llm_provider.Types.Text (Yojson.Safe.to_string data) :: List.map picture pictures)
         ()
       |> Keeper_tool_execution.of_tool_result)

let handle ?is_keeper ?renderer ~base_path ~public_base ~keeper ~args () =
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
     | Look { artifact_id; revision; screen; first } ->
       look ?renderer ~base_path ~keeper ~start_time ~artifact_id ~revision ~screen ~first ()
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
        | Draft.Saved { rev; blocks; merged } ->
          Eio.Cancel.protect (fun () ->
            Draft.saved_receipt_to_json ~submitted:save
              ~next_request:(Draft_block.Draft_request_id.fresh ())
              ~rev ~blocks ~merged
            |> ok_result ~base_path start_time)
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
     | Publish { target; draft_revision; recover_publication; title; summary; task_id; goal_id } ->
       (match
          Store.publish ~base_path ~actor:keeper ~target ~draft_revision
            ?recover_publication ?title ?summary ~task_id ~goal_id ()
        with
        | Store.Published { publication; draft; already_current } ->
          Eio.Cancel.protect (fun () ->
            ok_result ~base_path start_time
              (`Assoc
                 ([ "status", `String "published"
                  ; "already_current", `Bool already_current
                  ; "draft_revision", `Int draft_revision
                  ; Discovery.latest_read_field ~id:draft.target.artifact_id
                  ; "artifact",
                    Published_artifact.summary_to_json
                      ~id:draft.target.artifact_id publication
                  ; "target", Draft.target_to_json draft.target
                  ; "base_publication", `Int draft.base_publication
                  ; "base_sha256", `String (Agent_core_sha256.to_hex draft.base_sha256)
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
                 "Publication revision %d succeeded. To finish recording the draft base, repeat the same publish call with recover_publication set to %d."
                 publication publication)
            (`Assoc
               [ "status", `String "base_uncertain"
               ; "target", Draft.target_to_json target
               ; "draft_revision", `Int draft_revision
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
