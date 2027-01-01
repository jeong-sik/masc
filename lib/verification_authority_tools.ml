(** See [verification_authority_tools.mli]. *)

(* The tool names the evaluator may call. Parsed once at the dispatch boundary
   so the rest of this module matches on a constructor: a name that is not one
   of these cannot reach an implementation, and adding a tool without wiring it
   fails to compile. *)
type tool =
  | Read_file
  | Search_files
  | Web_fetch
  | Board_source
  | Task_source
  | Artifact_source
[@@deriving enumerate]

let tool_name = function
  | Read_file -> "tool_read_file"
  | Search_files -> "tool_search_files"
  | Web_fetch -> "masc_web_fetch"
  | Board_source -> "masc_board_post_get"
  | Task_source -> Keeper_tooling.Name.(to_string Tasks_list)
  | Artifact_source -> "keeper_artifact_read"
;;

let of_tool_name name =
  List.find_opt (fun tool -> String.equal (tool_name tool) name) all_of_tool
;;

(* The Board reader is always offered. The Task reader comes only when the
   submission froze a Task. The artifact reader is listed beside the
   web fetch it continues, so each surface names it in its own tool list. *)
let source_tools submitted_evidence =
  let has_task_source = List.exists (function
    | Workspace_verification_store.Evidence_collaboration {reference; _} ->
      (match Workspace_verification_store.collaboration_reference reference with
       | Some (Workspace_verification_store.Task_source, _) -> true
       | Some (Workspace_verification_store.Board_source, _) | None -> false)
    | Evidence_note _ | Evidence_artifact _ | Evidence_artifact_body _
    | Evidence_check _
    | Evidence_invalid_reference
    | Evidence_artifact_unreadable _ | Evidence_artifact_binary _ -> false) submitted_evidence in
  Board_source
  :: (if has_task_source then [Task_source] else [])

(* One text artifact of the submission. The record itself holds a text up to
   the inline cap, and [held] is that text. A larger one is in the blob store
   and [held] is [None]. The bytes give it one address either way, so a call
   names the same text by its reference or by its sha256. *)
type submitted_text =
  { reference : string
  ; sha256 : Agent_core_sha256.t
  ; held : string option
  }

let submitted_text : Workspace_verification_store.submitted_evidence_item -> submitted_text option =
  function
  | Evidence_artifact { reference; content; bytes = _ } ->
    Some
      { reference
      ; sha256 = Agent_core_sha256.digest_string content
      ; held = Some content
      }
  | Evidence_artifact_body { reference; blob } ->
    Some { reference; sha256 = blob.Tool_output.sha256; held = None }
  | Evidence_collaboration _ | Evidence_check _ | Evidence_note _
  | Evidence_invalid_reference
  | Evidence_artifact_unreadable _ | Evidence_artifact_binary _ -> None
;;

type t =
  { read_authority : Keeper_sandbox_remote_lane.read_authority option
  ; config : Workspace.config
  ; submitted_evidence : Workspace_verification_store.submitted_evidence_item list
  ; submitted_texts : submitted_text list
  ; producer_scope : producer_scope
  ; tools : (tool * Keeper_tool_descriptor.t) list
  ; stored_pages : Agent_core_sha256.t list Atomic.t
  }

and producer_scope =
  | Keeper_producer of {meta : Keeper_meta_contract.keeper_meta; root : string}
  | Workspace_producer of string
  | Recorded_only

let exact_task_source_schema =
  `Assoc ["type", `String "object";
    "properties", `Assoc ["task_ids", `Assoc ["type", `String "array";
      "items", `Assoc ["type", `String "string"; "minLength", `Int 1];
      "minItems", `Int 1; "maxItems", `Int 1]];
    "required", `List [`String "task_ids"]; "additionalProperties", `Bool false]

(* A Keeper's keeper_artifact_read pages, searches and filters a stored text
   by sha256. A review's reader takes that same request, and also lets a call
   name a text artifact of the submission by its reference. The other
   properties are the Keeper reader's own, so their bounds do not drift. A flat
   schema cannot require one of the two names; the read refuses a call that
   gives neither or both. *)
let submitted_artifact_property =
  ( "reference"
  , `Assoc
      [ "type", `String "string"
      ; ( "description"
        , `String
            "Exact reference of one submitted text artifact, spelled as the \
             evidence list spells it (for example artifact:evidence/run.log). \
             Pass it instead of sha256." )
      ] )
;;

let text_sha256_description =
  "sha256 of a text of this review, instead of reference: the \
   full_text_sha256 a masc_web_fetch result named, the sha256 a text artifact \
   of the evidence list names, or the sha256 this tool answered with. No other \
   stored content is readable."
;;

(* The Keeper description speaks of blob markers a review never sees. *)
let with_description description = function
  | `Assoc members ->
    `Assoc (("description", `String description) :: List.remove_assoc "description" members)
  | other -> other
;;

let artifact_reader_schema (keeper : Keeper_tool_descriptor.t) =
  let open Result.Syntax in
  let* fields =
    match keeper.input_schema with
    | `Assoc fields -> Ok fields
    | _ -> Error "keeper_artifact_read input is not an object schema"
  in
  let* properties =
    match List.assoc_opt "properties" fields with
    | Some (`Assoc properties) -> Ok properties
    | _ -> Error "keeper_artifact_read declares no object properties"
  in
  let properties =
    List.map
      (fun (name, property) ->
         name,
         if String.equal name "sha256"
         then with_description text_sha256_description property
         else property)
      properties
  in
  Ok
    (`Assoc
       [ "type", `String "object"
       ; "properties", `Assoc (properties @ [ submitted_artifact_property ])
       ; "additionalProperties", `Bool false
       ])
;;

(* A cursor continues the exact source page it names. A Board thread's page
   was selected by comment arguments, so its cursor carries them as [select]
   and a continuation repeats nothing but the source id. [select] offers the
   descriptor's own comment arguments, under the names the source reader
   reads a page selection with, so the schema and the reader name the same
   members. Their descriptions are left out, as a cursor is copied and not
   written. *)
let cursor_description =
  "Continue with next_cursor from a source_json_page: pass this cursor object \
   as cursor and keep the same source id. Concatenate content until \
   next_cursor is null to recover exact source JSON. A cursor that carries \
   select continues that page on its own: the comment arguments need not be \
   repeated, and repeating a different selection is refused."

let without_description = function
  | `Assoc members -> `Assoc (List.remove_assoc "description" members)
  | other -> other
;;

let source_pagination_schema = function
  | `Assoc fields ->
    let open Result.Syntax in
    let* properties = match List.assoc_opt "properties" fields with
      | Some (`Assoc properties) -> Ok properties
      | _ -> Error "source descriptor properties must be an object" in
    let selection =
      match List.filter (fun (name, _) -> List.mem name Verification_collaboration_evidence.comment_argument_names) properties with
      | [] -> []
      | selected ->
        [ ( "select"
          , `Assoc
              [ "type", `String "object"
              ; "description", `String "The comment arguments that selected the page this cursor continues"
              ; "properties", `Assoc (List.map (fun (name, property) -> name, without_description property) selected)
              ; "additionalProperties", `Bool false ] ) ] in
    let cursor =
      `Assoc
        [ "type", `String "object"
        ; "description", `String cursor_description
        ; "properties",
          `Assoc
            ([ ("source_sha256", `Assoc ["type", `String "string"])
             ; ("byte_offset", `Assoc ["type", `String "integer"; "minimum", `Int 1]) ]
             @ selection)
        ; "required", `List [`String "source_sha256"; `String "byte_offset"]
        ; "additionalProperties", `Bool false ]
    in
    Ok (`Assoc (("properties", `Assoc (("cursor", cursor) :: properties)) :: List.remove_assoc "properties" fields))
  | _ -> Error "source descriptor schema must be an object"
;;

(* A review reads where its producer's work was captured, on the read
   authority {!create} captured. The Keeper's Read and Grep let a call name
   another endpoint; a review is not offered that argument, and the handlers
   refuse it on a captured authority. *)
let without_endpoint_argument = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (function
           | "properties", `Assoc properties ->
             "properties", `Assoc (List.remove_assoc "endpoint" properties)
           | field -> field)
         fields)
  | other -> other
;;

let descriptor_of_tool tool =
  match Keeper_tool_descriptor.descriptors_for_internal (tool_name tool) with
  | [ descriptor ] ->
    (match tool with
     | Board_source ->
       Result.map (fun input_schema -> tool, { descriptor with input_schema })
         (source_pagination_schema descriptor.input_schema)
     | Task_source ->
       Result.map (fun input_schema -> tool, { descriptor with input_schema })
         (source_pagination_schema exact_task_source_schema)
     | Artifact_source ->
       Result.map (fun input_schema -> tool, { descriptor with input_schema })
         (artifact_reader_schema descriptor)
     | Read_file | Search_files ->
       Ok
         ( tool
         , { descriptor with
             input_schema = without_endpoint_argument descriptor.input_schema
           } )
     | Web_fetch -> Ok (tool, descriptor))
  | [] ->
    Error
      (Printf.sprintf
         "tool %s is missing from the keeper descriptor registry"
         (tool_name tool))
  | descriptors ->
    Error
      (Printf.sprintf
         "tool %s has %d keeper descriptors"
         (tool_name tool)
         (List.length descriptors))
;;

let rec resolve_tools = function
  | [] -> Ok []
  | tool :: rest ->
    let open Result.Syntax in
    let* descriptor = descriptor_of_tool tool in
    let* descriptors = resolve_tools rest in
    Ok (descriptor :: descriptors)
;;

let scope ~config = function
  | Verification_producer.Host (host, None) ->
    Workspace_producer (Workspace_verification_store.bound_host_root host)
  | Host (host, Some meta) ->
    Keeper_producer {meta; root = Workspace_verification_store.bound_host_root host}
  | Endpoint meta ->
    let root = Keeper_sandbox.host_root_abs_of_meta ~config meta
               |> Env_config_core.strip_trailing_slashes in
    Keeper_producer {meta; root}

let ownership_root t =
  match t.producer_scope with
  | Keeper_producer {root; _} | Workspace_producer root -> Some root
  | Recorded_only -> None

let refused = Keeper_sandbox_remote_lane.refused

let surface ~config ~submitted_evidence producer_scope =
  let open Result.Syntax in
  let files = match producer_scope with
    | Keeper_producer _ -> [Read_file; Search_files]
    | Workspace_producer _ -> [Read_file]
    | Recorded_only -> [] in
  let* tools = resolve_tools
    (files @ [Web_fetch; Artifact_source] @ source_tools submitted_evidence) |> refused in
  let* read_authority = match producer_scope with
    | Recorded_only | Workspace_producer _ -> Ok None
    | Keeper_producer {meta; _} ->
      Keeper_sandbox_remote_lane.capture_read_authority ~config ~meta () in
  Ok { read_authority; config; producer_scope; tools
     ; submitted_evidence
     ; submitted_texts = List.filter_map submitted_text submitted_evidence
     ; stored_pages = Atomic.make [] }
;;

let create ~config ~producer ~submitted_evidence =
  let open Result.Syntax in
  let* source = Verification_producer.resolve ~config ~producer in
  surface ~config ~submitted_evidence (scope ~config source)
  |> Result.map_error Keeper_sandbox_remote_lane.unavailable_text
;;

(* Only a verified request may retain a review without live file access.
   An access or descriptor failure after resolution remains an error. *)
let review_surface ~config ~producer ~submitted_evidence =
  let module E = Keeper_sandbox_profile_laws.Evidence in
  let classify = function
    | Workspace_verification_store.Evidence_note _ -> E.Note
    | Evidence_collaboration _ -> E.Collaboration
    (* A shared record the submission keeps whole, as a collaboration source
       is: reading it needs no producer tree. *)
    | Evidence_check _ -> E.Collaboration
    | Evidence_invalid_reference -> E.Invalid_reference
    | Evidence_artifact _ | Evidence_artifact_body _
    | Evidence_artifact_unreadable _ | Evidence_artifact_binary _ -> E.File_item in
  let resolution = Verification_producer.resolve ~config ~producer in
  match E.choose_review resolution (List.map classify submitted_evidence) with
  | Live route -> surface ~config ~submitted_evidence (scope ~config route)
  | Evidence_only -> surface ~config ~submitted_evidence Recorded_only
  | Unavailable detail -> Error (Keeper_sandbox_remote_lane.Refused detail)
;;

(* The Goal proof surface. A Goal names no producer: it is a shared intent
   that any Keeper may advance, so there is no owned tree to bind the tools
   to. The root is the shared playground prefix — one fixed workspace
   location, the same for every Goal, derived from nothing the Goal happens
   to be linked to. Every producer's tree sits under it, so a measurement
   written anywhere in the workspace is reachable.

   [tool_search_files] is absent. Its containment runs through a Keeper's
   sandbox meta and this surface has no Keeper identity; reimplementing that
   jail here would be a second containment boundary to keep correct. The
   judge navigates from [root_layout] instead, which names the producers and
   the checkouts under them. *)
let create_goal_proof ~(config : Workspace.config) ~submitted_evidence =
  let open Result.Syntax in
  let* tools =
    resolve_tools ([Read_file; Web_fetch; Artifact_source] @ source_tools submitted_evidence) in
  let project_root =
    Workspace_verification_store.project_root_of_base_path config.base_path
  in
  let ownership_root =
    Env_config_core.strip_trailing_slashes
      (Filename.concat project_root Playground_paths.all_playgrounds_prefix)
  in
  Ok { read_authority=None; config; producer_scope = Workspace_producer ownership_root; tools
     ; submitted_evidence
     ; submitted_texts = List.filter_map submitted_text submitted_evidence
     ; stored_pages = Atomic.make [] }
;;

(* The listing answers one question for the evaluator: where do the paths the
   submitter wrote actually resolve. Two facts do that, and they are different
   facts.

   The immediate entries say what the root holds — [artifacts/] and the rest
   are read directly and need no prefix.

   The checkouts say where a repository-relative path has to be rooted, and
   they come from [Keeper_playground_checkouts], which finds a checkout by its
   [.git] entry wherever the keeper put it. This module must not scan for them
   itself: that module exists because three separate scans each hardcoded a
   [repos/] segment and each disagreed about what counted as a checkout.
   [repos/masc] is one keeper's own
   convention, written in its config, not a layout the system imposes — a
   keeper with a checkout at the top level or under another name is equally
   valid, and a fourth hardcoded scan here would miss it. *)
let root_entry_cap = 32

(* The Goal proof root lists producers rather than one producer's contents, so
   its cap is the number of producers a workspace is expected to carry, not the
   number of entries in one tree. A truncated producer list costs the judge a
   place it may not look; the live workspace carries 38. *)
let goal_root_entry_cap = 128

let children path =
  try Ok (Fs_compat.read_dir path) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (code, operation, _) ->
    Error (Printf.sprintf "%s: %s" operation (Unix.error_message code))
;;

(* What the judge may conclude about a checkout's age. The probe reads the
   local clone only, so every wording names the local [origin/<branch>] ref and
   none says the checkout is current with the remote's main: a file missing
   here is a fact about this tree, and it is a fact about main only when the
   tree is known to hold main's commit. [Current] is the one case where the
   local ref was seen to move within the freshness window, and it still does
   not read the remote. [Ahead], [Behind] and [Diverged] carry no observation
   time: [Ahead] says the ref may itself be behind the remote, and [Behind]
   and [Diverged] say files absent here may exist on that branch. *)
let describe_standing : Keeper_sandbox_control.checkout_freshness -> string = function
  | Keeper_sandbox_control.Current { target_ref; upstream_head; age_s; _ } ->
    Printf.sprintf
      "HEAD equals local %s (%s), last observed moving %ds ago; the remote was not compared"
      target_ref upstream_head age_s
  | Keeper_sandbox_control.Stale_ref { target_ref; upstream_head; age_s; _ } ->
    Printf.sprintf
      "HEAD equals local %s (%s), but that ref was last observed moving %s; it may be behind the remote"
      target_ref upstream_head
      (match age_s with
       | Some seconds -> Printf.sprintf "%ds ago" seconds
       | None -> "at an unknown time")
  | Keeper_sandbox_control.Ahead { target_ref; upstream_head; ahead } ->
    Printf.sprintf
      "HEAD is %d commit(s) ahead of local %s (%s); that ref may be behind the remote"
      ahead target_ref upstream_head
  | Keeper_sandbox_control.Behind { target_ref; upstream_head; behind } ->
    Printf.sprintf
      "HEAD is %d commit(s) behind local %s (%s); files absent here may exist on that branch"
      behind target_ref upstream_head
  | Keeper_sandbox_control.Diverged { target_ref; upstream_head; ahead; behind } ->
    Printf.sprintf
      "HEAD is %d commit(s) ahead and %d behind local %s (%s); files absent here may exist on that branch"
      ahead behind target_ref upstream_head
  | Keeper_sandbox_control.Freshness_unavailable reason ->
    (* A git error can span lines; the layout indents only a line's first row. *)
    Printf.sprintf
      "no comparison with main (%s); do not treat this tree as main"
      (String.concat " " (String.split_on_char '\n' (String.trim reason)))
;;

let checkout_marker = "(git checkout — a repository-relative path is rooted here)"

let describe_checkout (row : Keeper_sandbox_control.identity_row) =
  Printf.sprintf
    "  %s/    %s branch=%s head=%s; %s"
    row.Keeper_sandbox_control.identity_checkout_path
    checkout_marker
    (match row.Keeper_sandbox_control.identity_branch with
     | Some "HEAD" -> "HEAD (detached)"
     | Some branch -> branch
     | None -> "unreadable")
    (Option.value row.Keeper_sandbox_control.identity_head ~default:"unreadable")
    (describe_standing row.Keeper_sandbox_control.identity_freshness)
;;

(* Remote discovery describes the producer's actual endpoint tree. Its paths
   are not host checkout paths, so host git probes cannot establish identity. *)
let describe_unprobed_checkout (checkout : Keeper_playground_checkouts.checkout) =
  Printf.sprintf
    "  %s/    %s identity not probed on the producer endpoint; no comparison with main, do not treat this tree as main"
    checkout.relative_path
    checkout_marker
;;

let checkout_lines ~describe discovery =
  match discovery with
  | Error error ->
    Error (Keeper_playground_checkouts.scan_error_to_string error)
  | Ok (Keeper_playground_checkouts.Partial { limit; _ }) ->
    Error
      (Printf.sprintf
         "checkout discovery is partial: %s"
         (Keeper_playground_checkouts.limit_to_string limit))
  | Ok (Keeper_playground_checkouts.Complete checkouts) ->
    Ok (describe checkouts)
;;

let entry_lines entries ~cap =
  let entries = List.sort String.compare entries in
  let shown = List.filteri (fun index _ -> index < cap) entries in
  let omitted = List.length entries - List.length shown in
  let lines = List.map (fun entry -> "  " ^ entry) shown in
  if omitted <= 0 then lines
  else lines @ [ Printf.sprintf "  ... and %d more" omitted ]
;;

let entry_lines_of root ~cap =
  children root
  |> Result.map_error (fun detail ->
    Printf.sprintf "verification root unreadable: %s" detail)
  |> Result.map (fun entries -> entry_lines entries ~cap)
;;

let root_kind root =
  try Ok (Fs_compat.exact_path_kind ~follow:false root) with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Sys_error detail -> Error detail
  | Unix.Unix_error (code, operation, _) ->
    Error (Printf.sprintf "%s: %s" operation (Unix.error_message code))
;;

(* Nothing creates a workspace producer's playground: no boot, no sandbox.
   So its absence is a fact about the producer, not an unavailable surface,
   and the judge is told so in its own lookup section and rules on the
   evidence that is there (the snapshot's typed items, submitted Board
   posts, and URLs it opens).
   Treating it as unavailable deferred the review on every sweep and left
   every Task submitted over MCP in AwaitingVerification with nobody told:
   nine Tasks, 131 identical warning lines on 2026-09-11. A Keeper's root is
   different -- the sandbox creates it at boot, so its absence is
   infrastructure and stays a deferral. *)
let root_layout t =
  let open Result.Syntax in
  let host_layout root =
    let* entry_lines = entry_lines_of root ~cap:root_entry_cap in
    let* checkout_lines = checkout_lines
      ~describe:(fun checkouts -> List.map describe_checkout
        (Keeper_sandbox_control.checkout_identity_rows ~config:t.config checkouts))
      (Keeper_playground_checkouts.discover ~root) in
    Ok (Task.Anti_rationalization.Producer_tree (entry_lines @ checkout_lines))
  in
  match t.producer_scope with
  | Recorded_only -> Ok Task.Anti_rationalization.Producer_evidence_only
  | Keeper_producer {meta; root} ->
    (match Keeper_types_profile_sandbox.tree_location_of_profile meta.sandbox_profile with
     | Keeper_types_profile_sandbox.Shared_mount -> host_layout root
     | Keeper_types_profile_sandbox.Endpoint_owned ->
       let* layout = Keeper_sandbox_remote_checkouts.discover_layout
         ?read_authority:t.read_authority ~timeout_sec:Repo_git.inspection_timeout_sec ~config:t.config ~meta ()
         |> Result.map_error Keeper_playground_checkouts.scan_error_to_string in
       let* checkout_lines = checkout_lines
         ~describe:(List.map describe_unprobed_checkout)
         (Ok (Keeper_sandbox_remote_checkouts.layout_discovery layout)) in
       Ok (Task.Anti_rationalization.Producer_tree
         (entry_lines layout.entries ~cap:root_entry_cap @ checkout_lines)))
  | Workspace_producer root ->
  match root_kind root with
  | Ok Fs_compat.Exact_missing ->
    Ok (Task.Anti_rationalization.Producer_root_absent {root})
  | Ok (Fs_compat.Exact_unknown | Fs_compat.Exact_kind _) | Error _ -> host_layout root
;;

(* The Goal proof root holds every producer, so the checkout scan that maps one
   producer's tree does not apply: it walks all of them at once and stops on
   the reported-checkout budget long before it is done. That stop is an
   [Error], so running it here deferred every Goal review and the lane
   committed no verdict at all (observed live 2026-08-23 on a workspace with
   38 producers: "checkout budget exhausted (budget 32)", 0.85s, evaluator
   never reached).

   The scan is an [Error] once it finds more than [max_reported_checkouts]
   checkouts (32; the live workspace had 41), so it completes only on small
   workspaces. Leaving it out removes nothing the judge could use: the lookup
   surface is [Read_file] and [Web_fetch], neither lists a directory, and the
   path the judge opens comes from the Goal's metric, not from this listing.
   The listing tells the judge which producer directories exist under the
   root. The cap is per-producer-entry and states its own omissions. *)
let goal_proof_root_layout t =
  match ownership_root t with
  | Some root -> entry_lines_of root ~cap:goal_root_entry_cap
  | None -> Error "Goal proof needs a shared root"
;;

(* ================================================================ *)
(* Schemas                                                          *)
(* ================================================================ *)

(* The lookup surface reads images as visual input for the judge -- a fact of
   this surface, not of the keeper descriptor it starts from. Named so the
   schema-parity test reuses the same spelling instead of restating it. *)
let image_delivery_note =
  "Image files are delivered as visual input with byte count and SHA-256; \
   read them without line offset/limit. PDF files are inspected whole with Poppler; \
   the result contains the source SHA-256/bytes, parsed page count and text, \
   and every rendered page as visual input. PPTX files are inspected whole with \
   python-pptx and LibreOffice: ordered slide text, speaker notes, and every \
   rendered slide are returned with the original source identity. Animations \
   and embedded audio/video playback are not inspected. MP4 files are inspected \
   whole with FFprobe and FFmpeg: original source SHA-256/bytes, stream metadata \
   and direct complete audio/video decode results are returned. That decode is \
   not a visual frame inspection or an accessibility verdict."

let schema_of_tool (tool, (descriptor : Keeper_tool_descriptor.t)) : Types_core.tool_schema =
  { Types_core.name = tool_name tool
  ; description =
      (match tool with
       | Read_file -> descriptor.description ^ " " ^ image_delivery_note
       | Board_source ->
         "Read a Board post and its paginated comments frozen in this verification submission, including identities and full metadata. Large sources return source_json_page content fragments under the bridge byte budget; follow next_cursor to null and concatenate exact JSON before reviewing. Task reviews can read shared posts and Direct posts their producer authored or is recorded as a recipient of; Goal reviews read shared workspace posts only. Read-only: no posting, voting or adoption."
       | Task_source ->
         "Read exactly one Task frozen by an explicit task:<id> reference in this verification submission. Supply task_ids with that one id. Includes the canonical Task state, completion timestamp and notes plus primary backlog revision; no live listing, recovery snapshot or other Task is read. A Done row is committed state, not complete approval history or external acceptance. Large sources return source_json_page fragments; follow next_cursor to null and concatenate the exact JSON. Read-only."
       | Artifact_source ->
         "Read one text of this review. Name it by reference, the exact reference of a text artifact in the evidence list, or by sha256: the full text of a long masc_web_fetch result of this review (the full_text_sha256 its [TRUNCATED ...] marker names), or a text artifact of this submission (the sha256 its evidence line names, or the one this tool answered with). No other stored content is readable. Both names take the same reads. contains returns the lines that hold an exact text. filter runs a jq program over the whole text. With neither, one page comes back; if eof is false, call again with offset = next_offset. A submitted artifact serves the content captured at submission, never the producer's current file. Read-only."
       | Search_files | Web_fetch -> descriptor.description)
  ; input_schema = descriptor.input_schema
  }
;;

let schemas t = List.map schema_of_tool t.tools

(* ================================================================ *)
(* Dispatch                                                         *)
(* ================================================================ *)

(* How one call ended. A closed sum rather than a string because the log level
   is derived from it: a rejected call reported at the same level as a resolved
   one is invisible in exactly the case an operator needs to see. *)
type lookup_outcome =
  | Resolved
  | Rejected
  | Unknown_tool
  | Invalid_input

let lookup_outcome_label = function
  | Resolved -> "resolved"
  | Rejected -> "rejected"
  | Unknown_tool -> "unknown_tool"
  | Invalid_input -> "invalid_input"
;;

let lookup_outcome_level = function
  | Resolved -> Log.Info
  | Rejected | Unknown_tool | Invalid_input -> Log.Warn
;;

(* What the judge ran, and whether it got an answer. An operator reading the
   logs otherwise cannot tell a review that inspected the tree from one that
   only read the submitted snapshot, and that difference is the whole point of
   this surface. Output is never logged — only the tool name and the model's own
   arguments, which the run registry records anyway. *)
let log_call t ~name ~argument ~outcome =
  Log.Task.emit
    (lookup_outcome_level outcome)
    (Printf.sprintf
       "[verification-lookup] tool=%s root=%s argument=%s outcome=%s"
       name
       (Option.value (ownership_root t) ~default:"(evidence only)")
       argument
       (lookup_outcome_label outcome))
;;

type run_error =
  | Tool_failed of
      { class_ : Tool_result.tool_failure_class
      ; detail : string
      }
  | Collaboration_error of Verification_collaboration_evidence.error

(* [Keeper_tool_execution.t] carries the runtime's own disposition. A failed
   call has to reach the model as [Error]: handing back [raw_output] on both
   paths would let a build that never ran read like one that produced no
   findings. The class goes with it, because it is what tells the model whether
   to correct the call, look elsewhere or report a broken runtime, and only the
   tool knows which. A review has no turn that a deferred effect could resume,
   so a deferral is the runtime's failure here. *)
let result_of_execution (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Completed () -> Ok execution.raw_output
  | Tool_result.Failed class_ ->
    Error (Tool_failed { class_; detail = execution.raw_output })
  | Tool_result.Deferred () ->
    Error (Tool_failed { class_ = Tool_result.Runtime_failure; detail = execution.raw_output })
;;

(* The sha256 a masc_web_fetch result names for the full text it stored. A long
   page comes back as a window around a marker, and a cached answer carries the
   same hash as the fetch that stored it, so the result is where both paths
   cross. A failed fetch names none. *)
let stored_page_of_result (result : Tool_result.result) =
  match Tool_result.data result with
  | `Assoc fields ->
    (match List.assoc_opt "full_text_sha256" fields with
     | Some (`String sha256) -> Result.to_option (Agent_core_sha256.of_hex sha256)
     | _ -> None)
  | _ -> None
;;

(* Lookups of one review may run at once. The list is replaced by a compare
   and swap, so a concurrent fetch never drops the hash another one added. *)
let remember_stored_page stored_pages sha256 =
  let rec loop () =
    let current = Atomic.get stored_pages in
    if not (List.exists (Agent_core_sha256.equal sha256) current)
       && not (Atomic.compare_and_set stored_pages current (sha256 :: current))
    then loop ()
  in
  loop ()
;;

(* What one call names a text by. *)
type text_name =
  | Reference of string
  | Sha256 of Agent_core_sha256.t

let no_text_has_that_sha256 =
  Verification_collaboration_evidence.Access_denied
    "no text of this review has that sha256. Read a text by the reference the \
     evidence list gives it, or by the full_text_sha256 a masc_web_fetch of \
     this review returned. A hash quoted in a note or a post is not enough"
;;

(* Why this review has no text under the name a call gave. *)
let no_text_under ~submitted_evidence name =
  let unavailable detail = Some (Verification_collaboration_evidence.Source_unavailable detail) in
  let binary_has_no_text format =
    unavailable
      (Printf.sprintf "this artifact is binary (%s), and this tool reads text"
         (Workspace_verification_store.binary_format_to_string format))
  in
  let submitted_without_text (item : Workspace_verification_store.submitted_evidence_item) =
    match item, name with
    | Evidence_artifact_binary { reference; format; _ }, Reference asked
      when String.equal reference asked -> binary_has_no_text format
    | Evidence_artifact_binary { sha256; format; _ }, Sha256 asked
      when Agent_core_sha256.equal sha256 asked -> binary_has_no_text format
    | Evidence_artifact_unreadable { reference; reason }, Reference asked
      when String.equal reference asked ->
      unavailable
        (Printf.sprintf
           "this artifact could not be read when it was submitted (%s), so the \
            submission holds no text of it"
           (Workspace_verification_store.evidence_read_failure_code reason))
    | ( ( Evidence_artifact _ | Evidence_artifact_body _ | Evidence_artifact_binary _
        | Evidence_artifact_unreadable _ | Evidence_collaboration _ | Evidence_check _
        | Evidence_note _ | Evidence_invalid_reference )
      , (Reference _ | Sha256 _) ) -> None
  in
  match List.find_map submitted_without_text submitted_evidence, name with
  | Some error, (Reference _ | Sha256 _) -> error
  | None, Reference _ ->
    Verification_collaboration_evidence.Access_denied
      "no text artifact of this submission has that reference"
  | None, Sha256 _ -> no_text_has_that_sha256
;;

(* What a review may read from the workspace's blob store. Two kinds of sha256
   are admitted: one this surface's own masc_web_fetch answered with, and one of
   a text the submission holds. Both name bytes the review was handed. A sha256
   merely quoted in a note, a prompt or a Board post names no readable text
   here: the blob store also holds every Keeper's stored tool results, and a
   verdict's reason travels back to the producer. The record itself is written
   by the server's submit path only: a producer names references and never
   writes record bytes. *)
let is_text_of_review t sha256 =
  List.exists (Agent_core_sha256.equal sha256) (Atomic.get t.stored_pages)
  || List.exists (fun text -> Agent_core_sha256.equal text.sha256 sha256) t.submitted_texts
;;

(* The Keeper reader's request for the text one call names. A call gives one
   name, and the rest of the request is that reader's to parse, so a text is
   paged, searched and filtered the same way under either name. *)
let request_by_sha256 t args =
  let open Result.Syntax in
  let invalid message = Error (Verification_collaboration_evidence.Invalid_request message) in
  let no_text name = Error (no_text_under ~submitted_evidence:t.submitted_evidence name) in
  match args with
  | `Assoc fields ->
    let* sha256 =
      match List.assoc_opt "reference" fields, List.assoc_opt "sha256" fields with
      | Some (`String reference), None ->
        (match List.find_opt (fun text -> String.equal text.reference reference) t.submitted_texts with
         | Some text -> Ok text.sha256
         | None -> no_text (Reference reference))
      | None, Some (`String sha256) ->
        (match Agent_core_sha256.of_hex sha256 with
         | Ok sha256 -> if is_text_of_review t sha256 then Ok sha256 else no_text (Sha256 sha256)
         (* What is no digest at all names no text either, and gets that answer. *)
         | Error (_ : Agent_core_sha256.hex_error) -> Error no_text_has_that_sha256)
      | Some _, Some _ -> invalid "pass reference or sha256, not both"
      | Some _, None -> invalid "reference is a string"
      | None, Some _ -> invalid "sha256 is a string"
      | None, None ->
        invalid
          "pass reference for a text artifact of the evidence list, or sha256 \
           for the full text a masc_web_fetch of this review stored"
    in
    Ok
      (`Assoc
         (("sha256", `String (Agent_core_sha256.to_hex sha256))
          :: List.filter (fun (name, _) -> not (List.mem name [ "reference"; "sha256" ])) fields))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    invalid "the read is an object naming reference or sha256"
;;

let held_text t sha256 =
  Option.bind
    (List.find_opt (fun text -> Agent_core_sha256.equal text.sha256 sha256) t.submitted_texts)
    (fun text -> text.held)
;;

(* The review loop sends the judge's results through [lookup_result_projection],
   so a page is held to that projection's ceiling, the one the bridge applies to
   it. *)
let fits_ceiling =
  Tool_projection.within_ceiling
    ~model_projection:Task.Anti_rationalization.lookup_result_projection
;;

(* The producer's meta binds the jail. [turn_sandbox_factory] is a keeper-turn
   construct and the judge has no turn of its own, so it passes [None] — the
   one caller outside a turn. That names what the judge lacks, not what it may
   read: a Docker producer's tree is a shared mount the read backend reaches
   through its own container, and a microvm producer's guest is named by the
   keeper and the base path, so the backend attaches to a running one. Neither
   route lets the judge start anything or touch the host outside the
   playground, which is the property [None] is protecting. *)
let run t tool ~args =
  let collaboration_read read =
    read ~submitted_evidence:t.submitted_evidence ~args
    |> Result.map Yojson.Safe.to_string
    |> Result.map_error (fun error -> Collaboration_error error)
  in
  match t.producer_scope, tool with
  | Keeper_producer {meta=producer_meta; _}, Read_file ->
    (match t.read_authority with
     | None -> Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
         ~fits_ceiling ~turn_sandbox_factory:None ~config:t.config ~meta:producer_meta ~args
     | Some read_authority -> Keeper_tool_filesystem_runtime.handle_read_file_with_authority
         ~fits_ceiling ~read_authority ~turn_sandbox_factory:None ~config:t.config
         ~meta:producer_meta ~args)
    |> result_of_execution
  | Keeper_producer {meta=producer_meta; _}, Search_files ->
    (match t.read_authority with
     | None -> Keeper_workspace_ops.handle_tool_search_files_with_outcome
         ~turn_sandbox_factory:None ~config:t.config ~meta:producer_meta ~args
     | Some read_authority -> Keeper_workspace_ops.handle_tool_search_files_with_authority
         ~read_authority ~turn_sandbox_factory:None ~config:t.config ~meta:producer_meta ~args)
    |> result_of_execution
  | Recorded_only, (Read_file | Search_files) ->
    Error
      (Tool_failed
         { class_ = Tool_result.Runtime_failure; detail = "no live producer tree was granted" })
  | Workspace_producer ownership_root, Read_file ->
    Keeper_tool_filesystem_runtime.handle_owned_read_file_with_outcome
      ~ownership_root
      ~args
    |> result_of_execution
  | Workspace_producer _, Search_files ->
    Error
      (Tool_failed
         { class_ = Tool_result.Runtime_failure
         ; detail = "workspace producers do not expose tool_search_files"
         })
  (* Evidence notes carry URLs (a PR, a CI run) the judge must be able to
     dereference itself — a producer's claim about a URL is not inspection
     (masc#28989: three genuinely-completed submissions rejected because the
     PR URL arrived as "a note, not proof"). The shared web-fetch tool owns
     the boundary guards: http/https only, private-network and localhost
     targets refused, validated redirects, bounded extraction. It reads the
     public internet, not the producer tree, so it is producer-scope
     independent; it dispatches directly because the judge has no turn
     continuation for a Gate to resume. *)
  | (Keeper_producer _ | Workspace_producer _ | Recorded_only), Board_source ->
    collaboration_read Verification_collaboration_evidence.read_board
  | (Keeper_producer _ | Workspace_producer _ | Recorded_only), Task_source ->
    collaboration_read Verification_collaboration_evidence.read_task
  | (Keeper_producer _ | Workspace_producer _ | Recorded_only), Artifact_source ->
    (match request_by_sha256 t args with
     | Error error -> Error (Collaboration_error error)
     | Ok args ->
       Keeper_artifact_read.handle_held
         ~held:(held_text t)
         ~base_path:t.config.Workspace.base_path
         ~args
       |> result_of_execution)
  | (Keeper_producer _ | Workspace_producer _ | Recorded_only), Web_fetch ->
    let result =
      Tool_misc_web_fetch.handle
        ~base_path:t.config.Workspace.base_path
        ~fits_ceiling
        ~tool_name:(tool_name Web_fetch)
        ~start_time:(Tool_timing.start ())
        args
    in
    (match stored_page_of_result result with
     | Some sha256 -> remember_stored_page t.stored_pages sha256
     | None -> ());
    result
    |> Keeper_tool_execution.of_tool_result
    |> result_of_execution
;;


(* The probe read is bounded, but the whole-file escalation below is what the
   inspectors hash, copy to disk and decode. Without a ceiling the size is the
   submitter's choice: the read returns one OCaml string, [inspect] writes it
   back out and reads it again, so a single oversized artifact costs several
   times its own length in resident memory before any verdict exists. Reading
   one byte past the ceiling is what separates "this is the whole file" from
   "this file is over the limit" without loading the rest of it. Sits above the
   image byte limit, which stays the binding number for images. *)
(* One ceiling for every whole-media escalation on this surface. The number is
   the PDF inspection's, because that is where it was first needed and main now
   carries it; MP4 escalates through the same read and must not grow a second
   copy that can drift away from it. The name says media because both formats
   are bounded here. *)
let max_media_source_bytes = Verification_pdf_inspection.max_source_bytes

let media_result t tool ~name ~args ~start_time =
  match tool, args with
  | Read_file, `Assoc fields ->
    (match List.assoc_opt "path" fields with
     | Some (`String path) when String_util.is_valid_utf8 path ->
       let cwd =
         match List.assoc_opt "cwd" fields with Some (`String cwd) -> Some cwd | _ -> None
       in
       let limit = Env_config_keeper.KeeperVision.max_image_bytes () in
       let bytes =
         match t.producer_scope with
         | Keeper_producer {meta; _} ->
           (* Probe exact bytes so non-UTF-8 box sizes cannot shift the
              signature before format detection. *)
           (match Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?read_authority:t.read_authority
                    ~config:t.config ~meta ~path ?cwd
                    ~max_bytes:(min (limit + 1) Tool_shard_limits.read_file_default_max_bytes) () with
            | Error _ as error -> error
            | Ok probe ->
              (match (Verification_media_inspection.is_pdf path probe || Verification_media_inspection.is_presentation path || Verification_media_inspection.is_mp4 path probe), Image_format.of_bytes probe with
               | false, None -> Ok probe
               | true, _ -> Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?read_authority:t.read_authority
                   ~config:t.config ~meta ~path ?cwd
                   ~max_bytes:(max_media_source_bytes + 1) ()
               | false, Some _ -> Keeper_tool_filesystem_runtime.read_sandbox_raw_prefix ?read_authority:t.read_authority
                   ~config:t.config ~meta ~path ?cwd ~max_bytes:(limit + 1) ()))
         | Recorded_only ->
           Error (Keeper_sandbox_read_backend.Read_failed "no live producer tree was granted")
         | Workspace_producer ownership_root ->
           (match Keeper_tool_filesystem_runtime.read_owned_bytes
             ~ownership_root ~path ?cwd ~max_bytes:(limit + 1) () with
            | Ok probe when Verification_media_inspection.is_pdf path probe || Verification_media_inspection.is_presentation path || Verification_media_inspection.is_mp4 path probe ->
              (match Keeper_tool_filesystem_runtime.read_owned_bytes
                 ~ownership_root ~path ?cwd
                 ~max_bytes:(max_media_source_bytes + 1) () with
               | Error detail -> Error (Keeper_sandbox_read_backend.Read_failed detail)
               | Ok whole -> Ok whole)
            | (Ok _ | Error _) as result ->
              Result.map_error
                (fun detail -> Keeper_sandbox_read_backend.Read_failed detail)
                result)
       in
       (match bytes with
        (* Unreachable today: [bytes] above wraps every error as [Read_failed].
           Kept for exhaustiveness; [Workflow_rejection] stays the right class
           if a future refactor lets these variants through. *)
        | Error (Keeper_sandbox_read_backend.Missing_file detail)
        | Error (Keeper_sandbox_read_backend.Not_a_file detail) ->
          Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
            ~tool_name:name ~start_time detail)
        | Error (Keeper_sandbox_read_backend.Read_failed detail)
          when Verification_media_inspection.is_pdf path ""
               || Verification_media_inspection.is_presentation path
               || Verification_media_inspection.is_mp4 path "" ->
          Some (Tool_result.error ~failure_class:Tool_result.Runtime_failure
            ~tool_name:name ~start_time detail)
        | Error (Keeper_sandbox_read_backend.Read_failed _) ->
          None (* The ordinary Read preserves its own error contract. *)
        | Error (Keeper_sandbox_read_backend.Read_refused detail) ->
          Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
            ~tool_name:name ~start_time detail)
        (* Only an escalated whole-file read can reach this length: every other
           path here is already capped at the image byte limit or below. PPTX,
           MP4 and PDF all escalate to the same ceiling, so the check sits ahead
           of every one of them. *)
        | Ok bytes when String.length bytes > max_media_source_bytes ->
          Some (Tool_result.error ~failure_class:Tool_result.Policy_rejection
            ~tool_name:name ~start_time
            (Printf.sprintf
               "media_source_too_large: this verifier inspects at most %d bytes whole"
               max_media_source_bytes))
        | Ok bytes when Verification_media_inspection.is_presentation path ->
          if List.mem_assoc "offset" fields || List.mem_assoc "limit" fields then
            Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
              ~tool_name:name ~start_time "PPTX files are inspected whole; omit line offset and limit")
          else Some (Verification_media_inspection.presentation_result
            ~base_path:t.config.base_path ~name ~path ~bytes ~start_time ~max_image_bytes:limit)
        | Ok bytes when Verification_media_inspection.is_mp4 path bytes ->
          if List.mem_assoc "offset" fields || List.mem_assoc "limit" fields then
            Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
              ~tool_name:name ~start_time "MP4 files are inspected whole; omit line offset and limit")
          else Some (Verification_media_inspection.video_result
            ~base_path:t.config.base_path ~name ~path ~bytes ~start_time)
        | Ok bytes when Verification_media_inspection.is_pdf path bytes ->
          if List.mem_assoc "offset" fields || List.mem_assoc "limit" fields then
            Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
              ~tool_name:name ~start_time "PDFs are inspected whole; omit line offset and limit")
          else Some (Verification_media_inspection.pdf_result
            ~base_path:t.config.base_path ~name ~path ~bytes ~start_time ~max_image_bytes:limit)
        | Ok bytes ->
          (match Image_format.of_bytes bytes with
           | None -> None
           | Some format ->
             let media_type = Image_format.wire_mime format in
             let size = String.length bytes in
             if size > limit then
               Some (Tool_result.error ~failure_class:Tool_result.Policy_rejection
                 ~tool_name:name ~start_time "Image exceeds the configured image byte limit")
             else if List.mem_assoc "offset" fields || List.mem_assoc "limit" fields then
               Some (Tool_result.error ~failure_class:Tool_result.Workflow_rejection
                 ~tool_name:name ~start_time "Images are read whole; omit line offset and limit")
             else
               let data = `Assoc
                 [ "path", `String path; "media_type", `String media_type
                 ; "bytes", `Int size
                 ; "sha256", `String (Agent_core_sha256.hex bytes)
                 ; "visual_input", `Bool true ] in
               Some (Tool_result.make_ok ~tool_name:name ~start_time ~data
                 ~content_blocks:
                   [ Llm_provider.Types.Text (Yojson.Safe.to_string data)
                   ; Llm_provider.Types.image_block ~media_type
                       ~source:(Llm_provider.Types.Base64 (Base64.encode_exn bytes)) ] ()) ))
     | _ -> None)
  | (Read_file | Search_files | Web_fetch | Board_source | Task_source | Artifact_source), _ -> None
;;

let dispatch t ~name ~args =
  let start_time = Tool_timing.start () in
  let not_text ~class_ bytes =
    Error
      (Tool_failed
         { class_
         ; detail =
             Yojson.Safe.to_string
               (`Assoc
                  [ "code", `String "lookup_output_invalid_utf8"
                  ; "tool", `String name
                  ; "output_bytes", `Int (String.length bytes)
                  ; "output_sha256",
                    `String (Agent_core_sha256.hex bytes)
                  ; "error",
                    `String "The lookup returned non-UTF-8 bytes, not readable text. No text content was delivered. Binary file bytes are not a visual inspection."
                  ])
         })
  in
  let text_result = function
    | Ok text -> Tool_result.ok ~tool_name:name ~start_time text
    | Error (Tool_failed { class_; detail }) ->
      Tool_result.error ~failure_class:class_ ~tool_name:name ~start_time detail
    | Error (Collaboration_error error) ->
      let failure_class = match error with
        | Verification_collaboration_evidence.Invalid_request _ | Source_unavailable _ -> Tool_result.Workflow_rejection
        | Access_denied _ -> Tool_result.Policy_rejection
        | Storage_failed _ -> Tool_result.Runtime_failure in
      Tool_result.error ~failure_class ~tool_name:name ~start_time
        (Verification_collaboration_evidence.error_to_string error)
  in
  match List.find_opt (fun (tool, _) -> String.equal (tool_name tool) name) t.tools with
  | None ->
    let detail =
      Printf.sprintf
        "unknown tool %s; this review offers %s"
        name
        (String.concat ", " (List.map (fun (tool, _) -> tool_name tool) t.tools))
    in
    log_call t ~name ~argument:"" ~outcome:Unknown_tool;
    Tool_result.error ~failure_class:Tool_result.Workflow_rejection
      ~tool_name:name ~start_time detail
  | Some (tool, descriptor) ->
    let argument = Yojson.Safe.to_string args in
    (match
       Keeper_tool_descriptor_resolution.prepare_model_input_for_descriptor
         ~tool_name:name
         descriptor
         ~input:args
     with
     | Error rejection ->
       let detail = Tool_result.message rejection in
       log_call t ~name ~argument ~outcome:Invalid_input;
       Tool_result.error ~failure_class:Tool_result.Workflow_rejection
         ~tool_name:name ~start_time detail
     | Ok prepared_args ->
       (* Original image bytes and parser-rendered PDF pages travel as typed
          model content. Raw binary bytes are never a visual/text substitute. *)
       let result =
         match media_result t tool ~name ~args:prepared_args ~start_time with
         | Some result -> result
         | None -> text_result (
         match run t tool ~args:prepared_args with
         | (Ok text | Error (Tool_failed { detail = text; _ })) as result
           when String_util.is_valid_utf8 text -> result
         | Error (Collaboration_error _) as result -> result
         (* The read worked and what the call named holds no text. *)
         | Ok bytes -> not_text ~class_:Tool_result.Workflow_rejection bytes
         | Error (Tool_failed { class_; detail }) -> not_text ~class_ detail)
       in
       log_call
         t
         ~name
         ~argument
         ~outcome:(match result with Tool_result.Completed _ -> Resolved
           | Tool_result.Failed _ | Tool_result.Deferred _ -> Rejected);
       result)
;;

(* This capability is constructed from the host's submitted snapshot, never
   from a caller's dispatch closure or tool-name/layout assertions. *)
type task_review =
  { review_tools : t
  ; subject : Workspace_verification_store.request_header
  ; layout : Task.Anti_rationalization.lookup_root
  ; route : Yojson.Safe.t
  ; question_binding : string
  ; authority_binding : string
  }

let keeper_review_route (meta : Keeper_meta_contract.keeper_meta) route =
  `Assoc ["kind", `String "keeper"; "name", `String meta.name;
    "profile", `String (Keeper_types_profile_sandbox.sandbox_profile_to_string meta.sandbox_profile);
    "network", `String (Keeper_types_profile_sandbox.network_mode_to_string meta.network_mode);
    "route", route]

let review_route t =
  let open Result.Syntax in
  match t.producer_scope with
  | Workspace_producer _ -> Ok (`Assoc ["kind", `String "workspace"])
  | Recorded_only -> Ok (`Assoc ["kind", `String "evidence_only"])
  | Keeper_producer {meta; _} ->
    let* route = match meta.sandbox_profile with
      | Docker -> Ok (`Assoc ["kind", `String "shared_mount"])
      | Remote_ssh ->
        let* endpoint = Keeper_sandbox_ssh.resolve_endpoint
          ~base_path:t.config.base_path ~keeper_name:meta.name in
        Ok (`Assoc ["kind", `String "ssh"; "endpoint", `String (Exec_ssh_endpoint.to_toml endpoint)])
      | Micro_vm ->
        (match meta.microvm_backend with
         | Some Keeper_microvm_backend.Apple_container ->
           Keeper_sandbox_remote_lane.apple_snapshot_route ~config:t.config ~meta
         | None | Some (Keeper_microvm_backend.Nerdctl_kata | Keeper_microvm_backend.Microsandbox
                        | Keeper_microvm_backend.Firecracker) ->
           let* endpoint = Keeper_sandbox_remote_lane.attached_guest_endpoint ~config:t.config ~meta () in
           Ok (Keeper_sandbox_remote_lane.microvm_endpoint_route endpoint)) in
    Ok (keeper_review_route meta route)

let captured_review_route t =
  match t.producer_scope, t.read_authority with
  | Keeper_producer {meta; _}, Some authority ->
    Ok (keeper_review_route meta (Keeper_sandbox_remote_lane.read_authority_route authority))
  | (Workspace_producer _ | Keeper_producer _ | Recorded_only), None -> review_route t
  | (Workspace_producer _ | Recorded_only), Some _ -> Error "only a Keeper may own an endpoint"

let projection_digest projection =
  let open Result.Syntax in
  let* canonical = Lane_addon_action.canonical projection in
  Ok (Agent_core_sha256.hex (Yojson.Safe.to_string canonical))

let create_task_review ~config ~verification_id ~task_id ~producer ~evidence_access =
  let open Result.Syntax in
  match evidence_access with
  | Workspace_verification_store.Evidence_unavailable {request_id; reason} ->
    Error (Keeper_sandbox_remote_lane.Refused
      (Workspace_verification_store.evidence_access_failure_to_string ~request_id reason))
  | Evidence_available {request; items} ->
    if not (String.equal request.id verification_id && String.equal request.task_id task_id
      && String.equal request.worker producer)
    then Error (Keeper_sandbox_remote_lane.Refused
      "submitted evidence does not name this verification, task and producer")
    else
      let* review_tools = review_surface ~config ~producer ~submitted_evidence:items in
      let layout = match ownership_root review_tools with
        | Some root -> Task.Anti_rationalization.Producer_namespace {root}
        | None -> Task.Anti_rationalization.Producer_evidence_only in
      let* route = captured_review_route review_tools |> refused in
      let tool_json (tool : Types_core.tool_schema) =
        `Assoc ["name", `String tool.name; "description", `String tool.description;
          "input_schema", tool.input_schema] in
      (* The question is what the producer submitted. The authority is how a
         reviewer may look at it now. A later attempt keeps the question and
         takes the authority current at that attempt. *)
      let* question_binding = projection_digest (`Assoc ["purpose", `String "task_review_question";
        "subject", Workspace_verification_store.request_header_to_yojson request;
        "base_path", `String config.Workspace.base_path;
        "submitted_evidence", `List (List.map Workspace_verification_store.submitted_evidence_item_to_yojson items)])
        |> refused in
      let* authority_binding = projection_digest (`Assoc ["purpose", `String "task_review_authority";
        "ownership_root", Json_encode.string_opt (ownership_root review_tools);
        "route", route;
        "read_authority", (match review_tools.read_authority with None -> `Null
          | Some authority -> Keeper_sandbox_remote_lane.read_authority_identity authority);
        "schemas", `List (List.map tool_json (schemas review_tools))]) |> refused in
      Ok {review_tools; subject=request; layout; route; question_binding; authority_binding}

let task_review_question_binding t = t.question_binding
let task_review_authority_binding t = t.authority_binding
let task_review_base_path t = t.review_tools.config.base_path
let task_review_root t = t.layout
let task_review_tools t = t.review_tools
let task_review_subject t = t.subject

let validate_task_review t =
  let open Result.Syntax in
  let* route = review_route t.review_tools in
  if Yojson.Safe.equal route t.route then Ok ()
  else Error "verifier lookup route changed after authority preparation"

let task_review_lookup t : Task.Anti_rationalization.lookup_surface =
  { schemas = schemas t.review_tools
  ; dispatch = (fun ~name ~args ->
      match validate_task_review t with
      | Ok () -> dispatch t.review_tools ~name ~args
      | Error detail -> Tool_result.error ~failure_class:Tool_result.Policy_rejection
          ~tool_name:name ~start_time:(Tool_timing.start ()) detail)
  }

type goal_subject = {
  goal_id : string;
  request_id : string;
  criterion : Goal_store.criterion;
}

type goal_review = {
  goal_tools : t;
  goal_subject : goal_subject;
  goal_measurement : Goal_measurement.observation;
  goal_layout : string list;
  goal_question_binding : string;
  goal_authority_binding : string;
}

let create_goal_review ~config ~goal_id =
  let open Result.Syntax in
    let* goal, (request_id, criterion, submitted_evidence) =
      Goal_verification.bind_review config ~goal_id
      |> Result.map_error Goal_verification.review_binding_error_to_string in
    let subject = {goal_id; request_id; criterion} in
    let goal_measurement = Goal_measurement.latest_for_goal
      (Goal_measurement.load config) goal in
    let* goal_tools = create_goal_proof ~config ~submitted_evidence in
    let* goal_layout = goal_proof_root_layout goal_tools in
    let tool_json (tool : Types_core.tool_schema) =
      `Assoc ["name", `String tool.name; "description", `String tool.description;
        "input_schema", tool.input_schema] in
    (* The question is the pending proof the Goal asks to have checked. The
       authority is how a reviewer may look at it now. A later attempt keeps
       the question and takes the authority current at that attempt. *)
    let* goal_question_binding = projection_digest (`Assoc ["purpose", `String "goal_proof_review_question";
      "goal_id", `String subject.goal_id; "request_id", `String subject.request_id;
      "criterion", Goal_store.criterion_to_yojson subject.criterion;
      "base_path", `String config.Workspace.base_path;
      "submitted_evidence", `List (List.map
        Workspace_verification_store.submitted_evidence_item_to_yojson submitted_evidence)]) in
    let* goal_authority_binding = projection_digest (`Assoc ["purpose", `String "goal_proof_review_authority";
      "ownership_root", Json_encode.string_opt (ownership_root goal_tools);
      "schemas", `List (List.map tool_json (schemas goal_tools))]) in
    (* The report is context, not a grant. A retained original keeps the
       report it was asked with; an updated report cannot revoke that
       original's subject, submitted snapshot or read-only lookup authority. *)
    Ok {goal_tools; goal_subject=subject; goal_measurement; goal_layout;
      goal_question_binding; goal_authority_binding}

let goal_review_subject t = t.goal_subject
let goal_review_measurement t = t.goal_measurement
let goal_review_evidence t = t.goal_tools.submitted_evidence
let goal_review_question_binding t = t.goal_question_binding
let goal_review_authority_binding t = t.goal_authority_binding
let goal_review_root_layout t = t.goal_layout
let goal_review_base_path t = t.goal_tools.config.base_path
let goal_review_lookup t : Task.Anti_rationalization.lookup_surface =
  {schemas=schemas t.goal_tools; dispatch=dispatch t.goal_tools}
