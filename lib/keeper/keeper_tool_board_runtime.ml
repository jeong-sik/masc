open Keeper_types
open Keeper_meta_contract
open Keeper_types_profile
open Keeper_tool_shared_runtime

let assoc_replace key value fields =
  (key, value) :: List.filter (fun (name, _) -> name <> key) fields
;;

let keeper_board_meta ~source meta =
  let fields =
    match meta with
    | `Assoc fields -> fields
    | _ -> []
  in
  `Assoc (assoc_replace "source" (`String source) fields)
;;

;;

let without_if_revision = function
  | `Assoc fields ->
    `Assoc (List.filter (fun (key, _) -> key <> "if_revision") fields)
  | other -> other
;;

let snapshot_execution_of_response result response =
  match result.Keeper_tool_execution.disposition with
  | Tool_result.Completed () ->
    let data = Snapshot_protocol.to_yojson response in
    Keeper_tool_execution.success_data data
  | Tool_result.Deferred () | Tool_result.Failed _ -> result
;;

let cut_note total =
  Printf.sprintf
    "\n\n[cut here: the whole answer is %d bytes. Ask for fewer posts or fewer comments; a \
     post longer than this cannot be read further.]"
    total
;;

(* A result over the projection's ceiling becomes a stored file the model opens
   with keeper_artifact_read. A turn with the Board reads alone does not have
   that tool, so it gets the start of the text and is told the rest is cut. *)
let cut_to_inline ~result_projection (execution : Keeper_tool_execution.t) =
  let ceiling = Tool_output.inline_ceiling_bytes result_projection in
  let total = String.length execution.raw_output in
  match execution.disposition with
  | Tool_result.Completed () when total > ceiling ->
    let note = cut_note total in
    Keeper_tool_execution.success
      (String_util.utf8_prefix ~max_bytes:(ceiling - String.length note) execution.raw_output
       ^ note)
  | Tool_result.Completed () | Tool_result.Deferred () | Tool_result.Failed _ -> execution
;;

module For_testing = struct
  let snapshot_execution_of_response = snapshot_execution_of_response
  let cut_to_inline = cut_to_inline
end

let ensure_masc_board_post_args ~author ~source args =
  match args with
  | `Assoc fields ->
    let raw_meta =
      match List.assoc_opt "meta" fields with
      | Some (`Assoc _ as meta) -> meta
      | _ -> `Assoc []
    in
    let fields =
      List.filter
        (fun (k, _) ->
           k <> "author"
           && k <> "post_kind"
           && k <> "meta")
        fields
    in
    let has_hearth =
      List.exists
        (fun (k, v) ->
           k = "hearth"
           &&
           match v with
           | `String s -> String.trim s <> ""
           | _ -> false)
        fields
    in
    let fields =
      if has_hearth
      then fields
      else ("hearth", `String author) :: List.filter (fun (k, _) -> k <> "hearth") fields
    in
    `Assoc
      ([ "author", `String author
         (* Variant SSOT: bind the literal to the Variant constructor so a
          rename of [Automation_post] forces this site to update too.
          Same pattern family as #8354 / #8392. *)
       ; ( "post_kind"
         , `String (Masc_board_handlers.Board_core_classify.post_kind_to_string Board_types.Automation_post) )
       ; "meta", keeper_board_meta ~source raw_meta
       ]
       @ fields)
  | other -> other
;;

let bind_board_identity ~keeper_name board_name args =
  List.fold_left
    (fun args field -> assoc_override_string field keeper_name args)
    args
    (Board_tool_registry.identity_fields_for_board_name board_name)
;;

type on_board =
  meta:keeper_meta ->
  invocation:Agent_core.Tool_contract.Invocation.t option ->
  turn_ref:Ids.Turn_ref.t option ->
  result_projection:Tool_output.model_projection ->
  Tool_name.Board_name.t ->
  Yojson.Safe.t ->
  Tool_result.result

(* Whose call it is is said here, by the meta, and not by the arguments: they
   can come from the Keeper's own process. *)
let run_on_board ~(meta : keeper_meta) ~invocation:_ ~turn_ref ~result_projection board_name args =
  let name = Tool_name.Board_name.to_string board_name in
  let args = bind_board_identity ~keeper_name:meta.name board_name args in
  let args =
    match board_name with
    | Tool_name.Board_name.Board_post ->
      ensure_masc_board_post_args ~author:meta.name ~source:name args
    | Tool_name.Board_name.Board_post_get | Board_list | Board_post_update | Board_comment
    | Board_vote | Board_stats | Board_search | Board_comment_vote | Board_reaction
    | Board_hearths | Board_delete | Board_cleanup | Board_close | Board_reopen
    | Board_sub_board_create | Board_sub_board_list | Board_sub_board_get
    | Board_sub_board_update | Board_sub_board_delete -> args
  in
  let post_origin =
    match board_name with
    | Tool_name.Board_name.Board_post ->
      Some (Board.keeper_authored_origin ?turn_ref ~source:name ())
    | Tool_name.Board_name.Board_post_get | Board_list | Board_post_update | Board_comment
    | Board_vote | Board_stats | Board_search | Board_comment_vote | Board_reaction
    | Board_hearths | Board_delete | Board_cleanup | Board_close | Board_reopen
    | Board_sub_board_create | Board_sub_board_list | Board_sub_board_get
    | Board_sub_board_update | Board_sub_board_delete -> None
  in
  Board_tool_dispatch.handle_tool ?post_origin
    ~reader:(Keeper_board_audience.reader_for_keeper meta)
    ~result_boundary:(Tool_output.Projected_for_model result_projection)
    name args
;;

let on_board : on_board Atomic.t = Atomic.make run_on_board
let set_on_board run = Atomic.set on_board run

let handle_board_name_with_outcome
      ~(meta : keeper_meta)
      ~invocation
      ~turn_ref
      ~(result_projection : Tool_output.model_projection)
      ~(board_name : Tool_name.Board_name.t)
      ~(args : Yojson.Safe.t)
  =
  let run tool tool_args =
    (Atomic.get on_board) ~meta ~invocation ~turn_ref ~result_projection tool tool_args
  in
  let dispatch_board tool tool_args =
    Keeper_tool_execution.of_tool_result (run tool tool_args)
  in
  let dispatch_board_list args =
    match Snapshot_protocol.if_revision args with
    | Error message ->
      Keeper_tool_execution.failure
        ~class_:Tool_result.Policy_rejection
        (error_json message)
    | Ok if_revision ->
      let result =
        dispatch_board Tool_name.Board_name.Board_list (without_if_revision args)
      in
      (match result.disposition with
       | Tool_result.Failed _ | Tool_result.Deferred _ -> result
       | Tool_result.Completed _ ->
         let revision =
           Snapshot_protocol.revision_of_json
             ~namespace:"board"
             (`Assoc
               [ "snapshot", `String result.raw_output
               ; "args", without_if_revision args
               ])
         in
         let response =
           Snapshot_protocol.respond
             ~revision
             ~if_revision
             (`String result.raw_output)
         in
         snapshot_execution_of_response result response)
  in
  match board_name with
  | Tool_name.Board_name.Board_post ->
    let author = meta.name in
    let keeper_source = Tool_name.Board_name.to_string board_name in
    Log.Keeper.debug
      "%s called by %s, raw args: %s"
      keeper_source
      author
      (Yojson.Safe.pretty_to_string args);
    let result = run Tool_name.Board_name.Board_post args in
    let disposition = Tool_result.string_of_disposition result in
    let msg = Tool_result.message result in
    Log.Keeper.info
      "handle_tool result: disposition=%s msg=%s"
      disposition
      (String_util.utf8_safe ~max_bytes:203 ~suffix:"..." msg |> String_util.to_string);
    Keeper_tool_execution.of_tool_result result
  | Tool_name.Board_name.Board_post_get ->
    (match Json_util.get_string args "post_id" with
     | Some pid when String.trim pid <> "" ->
       dispatch_board Tool_name.Board_name.Board_post_get args
     | _ ->
       Keeper_tool_execution.failure
         ~class_:Tool_result.Policy_rejection
         (error_json
            ~fields:[ "reason", `String "missing_post_id" ]
            "masc_board_post_get requires post_id (format: p-xxxx). \
             You sent empty or missing post_id."))
  | Tool_name.Board_name.Board_list -> dispatch_board_list args
  | (Tool_name.Board_name.Board_post_update | Tool_name.Board_name.Board_comment | Tool_name.Board_name.Board_vote | Tool_name.Board_name.Board_stats | Tool_name.Board_name.Board_search | Tool_name.Board_name.Board_comment_vote | Tool_name.Board_name.Board_reaction | Tool_name.Board_name.Board_hearths | Tool_name.Board_name.Board_delete | Tool_name.Board_name.Board_cleanup | Tool_name.Board_name.Board_close | Tool_name.Board_name.Board_reopen | Tool_name.Board_name.Board_sub_board_create | Tool_name.Board_name.Board_sub_board_list | Tool_name.Board_name.Board_sub_board_get | Tool_name.Board_name.Board_sub_board_update | Tool_name.Board_name.Board_sub_board_delete) as board_name -> dispatch_board
      board_name
      args
;;

let handle_board_tool_with_outcome
      ~(meta : keeper_meta)
      ~invocation
      ~turn_ref
      ~(result_projection : Tool_output.model_projection)
      ~(name : string)
      ~(args : Yojson.Safe.t)
  =
  match Tool_name.Board_name.of_string name with
  | Some board_name ->
    let execution =
      handle_board_name_with_outcome ~meta ~invocation ~turn_ref ~result_projection ~board_name ~args
    in
    (match Keeper_meta_contract.masc_tools meta with
     | Keeper_masc_tools.Board_reads -> cut_to_inline ~result_projection execution
     | Keeper_masc_tools.Full | Keeper_masc_tools.No_tools -> execution)
  | None ->
    Keeper_tool_execution.failure
      ~class_:Tool_result.Policy_rejection
      (error_json ~fields:[ "tool", `String name ] "unknown_board_tool")
;;

let handle_board_tool ~meta ~result_projection ~name ~args =
  (handle_board_tool_with_outcome ~meta ~invocation:None ~turn_ref:None ~result_projection ~name ~args).raw_output
;;
