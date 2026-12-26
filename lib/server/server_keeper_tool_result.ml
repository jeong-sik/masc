open Masc
module Source = Keeper_tool_result_source
module Page = Keeper_tool_result_page
open Result.Syntax
let error status detail = status, `Assoc ["error",`String detail]

type request = {execution_id:string;offset:int;max_bytes:int;source_id:Agent_core_sha256.t option}
let request req =
  let fields=Uri.query (Uri.of_string req.Httpun.Request.target) in
  let value name = match List.filter (fun (key,_) -> String.equal key name) fields with
    | [] -> Ok None | [_,[value]] -> Ok (Some value)
    | _ -> Error (name ^ " must occur at most once with one value") in
  let* () = if List.for_all (fun (name,_) -> List.mem name
      ["execution_id";"offset";"max_bytes";"source_id";
       "expected_base_path";"expected_masc_root"]) fields then Ok ()
      else Error "Unknown original result query field" in
  let* execution_id=value "execution_id" in
  let* execution_id=match execution_id with
    | Some id when String.trim id<>"" -> Ok id
    | None | Some _ -> Error "execution_id is required" in
  let integer name default = let* value=value name in match value with
    | None -> Ok default
    | Some value ->
      (match Yojson.Safe.from_string value with
       | `Int n when n>=0 -> Ok n
       | _ -> Error ("Invalid nonnegative integer "^name)
       | exception Yojson.Json_error _ -> Error ("Invalid integer "^name)) in
  let* offset=integer "offset" 0 in
  let* max_bytes=integer "max_bytes" Keeper_artifact_read.default_max_bytes in
  let* source_id=value "source_id" in
  let* source_id=match source_id with
    | None when offset=0 -> Ok None
    | None -> Error "Continuation requires source_id"
    | Some text -> Agent_core_sha256.of_hex text |> Result.map Option.some
        |> Result.map_error (fun _ -> "Invalid original source_id") in
  if max_bytes < Keeper_artifact_read.minimum_max_bytes
     || max_bytes > Keeper_artifact_read.maximum_max_bytes
  then Error "max_bytes exceeds the declared page bounds"
  else Ok {execution_id;offset;max_bytes;source_id}

(* What the page serves when the recorded original is exactly one blob
   reference: the reference text as recorded, or the artifact it names. The
   artifact holds bytes the recorded text had redacted, so the route that asks
   for it carries the operator permission the artifact routes require. *)
type original = Recorded | Named_artifact

let respond ~original ~config ~keeper req =
  if not (Keeper_config.validate_name keeper) then error `Bad_request "Invalid keeper"
  else match request req with
    | Error detail -> error `Bad_request detail
    | Ok request ->
      let run () =
        let ledger = Dated_jsonl.open_store (Dated_jsonl.Store.at
            (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Tool_calls) in
        let* rows=Keeper_tool_call_index.by_execution_ids ~store:ledger
            ~keeper_name:keeper ~execution_ids:[request.execution_id]
          |> Result.map_error (error `Service_unavailable) in
        let* invocation=Source.invocation ~keeper
            ~execution_id:(Ids.Execution_id.of_string request.execution_id) ~rows
          |> Result.map_error (fun reason -> error
            (match reason with Source.Execution_missing -> `Not_found
             | Execution_ambiguous | Invalid_execution _ | Turn_mismatch _
             | Invalid_run _ | Invalid_occurrence _ | Result_missing -> `Conflict)
            (Source.error_to_string reason)) in
        let store=Dated_jsonl.open_store (Dated_jsonl.Store.keeper
            (Workspace.dated_store_root config) ~keeper Dated_jsonl.Store.Keeper.Turn_records) in
        let* record,_=Server_keeper_turn_records.read_exact ~store ~keeper
            ~turn_ref:(Source.turn_ref invocation)
          |> Result.map_error (fun detail -> error `Service_unavailable
              (Server_keeper_turn_records.exact_error_to_string detail)) in
        let* bound=Source.bind invocation record
          |> Result.map_error (fun reason -> error `Conflict (Source.error_to_string reason)) in
        let json value=Page.to_json ~keeper ~execution_id:request.execution_id value in
        match bound with
        | Source.Awaiting_turn -> Ok (`OK,json Page.Pending)
        | Untraced_turn -> Ok (`OK,json (Page.Unavailable Page.Turn_untraced))
        | Bound target ->
          let* reading=Keeper_tool_result_file.read ~config ~keeper target
            |> Result.map_error (error `Service_unavailable) in
          (* A recorded original that is exactly one blob reference stands for the
             artifact it names: the model saw only the reference, and the operator
             wants what the model could read through it. The digest is the server's
             own record of this execution, never a request field. *)
          let stored = match original with
            | Recorded -> None
            | Named_artifact ->
                (match Tool_output.decode_from_agent_core reading.body.content with
                 | Tool_output.Decoded artifact -> Some artifact
                 | Tool_output.Not_marker | Tool_output.Invalid_marker _ -> None) in
          let identity : Page.identity = match stored with
            | None -> {source_id=reading.source_id;sha256=reading.sha256;
                recorded_bytes=reading.body.recorded_bytes;is_error=reading.body.is_error}
            | Some artifact -> {source_id=artifact.sha256;sha256=artifact.sha256;
                recorded_bytes=artifact.bytes;is_error=reading.body.is_error} in
          let* ()=match request.source_id with
            | Some expected when not (Agent_core_sha256.equal expected identity.source_id) ->
                Error (error `Conflict "Original result source changed; retry this execution")
            | None | Some _ -> Ok () in
          let page_request : Keeper_artifact_read.request = {
            sha256=identity.sha256;offset=request.offset;max_bytes=request.max_bytes} in
          let read_page ~envelope = match stored with
            | None -> Keeper_artifact_read.page ~envelope page_request reading.body.content
                |> Result.map (fun page -> Some page) |> Result.map_error (error `Bad_request)
            | Some _ ->
                (match Keeper_artifact_read.read_stored_page ~envelope
                         ~base_path:config.Workspace.base_path page_request with
                 | Ok page -> Ok (Some page)
                 | Error Keeper_artifact_read.Absent -> Ok None
                 | Error (Keeper_artifact_read.Unreadable detail) ->
                     Log.Server.error "tool result blob read failed keeper=%s sha256=%s cause=%s"
                       keeper (Agent_core_sha256.to_hex identity.sha256)
                       (Tool_blob_store.fetch_error_to_string detail);
                     Error (error `Service_unavailable "The stored result could not be read")
                 | Error (Keeper_artifact_read.Page_not_representable detail) ->
                     Error (error `Bad_request detail)) in
          let render ?mcp_view mcp_images =
            let envelope = Page.page_envelope ?mcp_view ~mcp_images ~keeper
                ~execution_id:request.execution_id identity in
            let* page=read_page ~envelope in
            match page with
            | Some page -> Ok (`OK,envelope (Keeper_artifact_read.page_to_json page))
            | None -> Ok (`OK,json (Page.Unavailable Page.Original_not_retained)) in
          (* Optional display metadata must never crowd out the original.
             Continuations use the original wire budget without repeating it. *)
          if request.offset <> 0 then render []
          else
            let images = reading.body.mcp_images in
            let with_images ?mcp_view () = match images with
              | [] -> render ?mcp_view []
              | _ -> (match render ?mcp_view images with
                | Ok _ as page -> page
                | Error (`Service_unavailable, _) as unreadable -> unreadable
                | Error _ -> render ?mcp_view []) in
            match stored with
            | Some _ ->
                (* The display view is bound to the recorded text, not to the
                   artifact's bytes, so only the gallery travels. *)
                with_images ()
            | None ->
                let compact () =
                  (* Never allow a budget fallback to promote a line of untyped
                     prose as a second, fabricated structured result. *)
                  let mcp_view = if reading.body.mcp_recorded
                    then Some (Keeper_mcp_view.summary
                      ~sha256:(Agent_core_sha256.to_hex reading.sha256) reading.body.mcp_view)
                    else None in
                  with_images ?mcp_view () in
                (match reading.body.mcp_view with
                 | None -> compact ()
                 | Some mcp_view ->
                     (match render ~mcp_view images with
                      | Ok _ as page -> page
                      | Error _ -> compact ())) in
      match run () with Ok result -> result | Error result -> result

let response ~config ~keeper req = respond ~original:Recorded ~config ~keeper req
let artifact_response ~config ~keeper req = respond ~original:Named_artifact ~config ~keeper req
