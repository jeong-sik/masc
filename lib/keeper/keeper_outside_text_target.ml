module Channel = Keeper_continuation_channel
module Effect = Keeper_tool_effect
module Laws = Outside_text_laws

type destination =
  | Fixed
  | Delivery of Keeper_surface_post.delivery_target
  | Slack_message of { channel_id : string; message_ts : string }
  | Question of Channel.t

type t = { kind : Laws.effect_kind; destination : destination }

let fixed kind = { kind; destination = Fixed }

let private_destination target =
  match target.destination with
  | Fixed -> None
  | Delivery at -> Some (Keeper_surface_post.delivery_target_to_yojson at)
  | Slack_message { channel_id; message_ts } ->
    Some (`Assoc [ "slack_message", `List [`String channel_id; `String message_ts] ])
  | Question route -> Some (`Assoc [ "question", Channel.to_yojson route ])
;;

let still_applies reviewed current =
  Laws.target_matches (Option.equal Yojson.Safe.equal)
    reviewed.kind (private_destination reviewed)
    (Option.map (fun live -> live.kind, private_destination live) current)
;;

let resolve ~config ~(meta : Keeper_meta_contract.keeper_meta) ~continuation ~descriptor ~args =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  let resolve = function
    | Effect.Surface action ->
      (match Keeper_surface_target.surface_target ~config ~meta
               ~continuation_channel:continuation ~args action with
       | Error refusal -> Error refusal.Keeper_tool_execution.raw_output
       | Ok (`Target target) ->
         Ok { kind = Effect.post_effect ~continuation target
            ; destination = Delivery (Keeper_surface_post.delivery_target_of_post_target target) }
       | Ok (`Slack_message (channel_id, message_ts)) ->
         Ok { kind = Effect.slack_reaction_effect ~base_path ~keeper_name ~continuation
                       ~channel_id ~message_ts
            ; destination = Slack_message { channel_id; message_ts } })
    | Effect.Question ->
      (match Mcp_tool_runtime_ask.prepare_ask ~base_path ~keeper_name
               ~continuation_channel:continuation args with
       | Error detail -> Error detail
       | Ok (_, asked) ->
         Ok { kind = Effect.ask_effect ~continuation ~asked; destination = Question asked })
  in
  Effect.with_destination ~fixed:(fun kind -> Ok (fixed kind)) ~resolve descriptor args
;;

(* The place of a call whose effect needed none. Its tool or its input names it,
   and both are part of the question already, so an approval holds for this
   place only. A thread that names no channel is held by its message, which is in
   one channel. *)
let place_in_input ~base_path ~(meta : Keeper_meta_contract.keeper_meta) ~continuation descriptor args
  : Keeper_call_destination.look
  =
  let document = Keeper_call_destination.document ~base_path ~keeper_name:meta.name in
  match Effect.place descriptor args with
  | None -> Keeper_call_destination.nowhere
  | Some Effect.Document ->
    (* The text may be a stored file, which only the publication reads. *)
    (match args with
     | `Assoc fields ->
       (match Published_artifact.update_of_fields fields with
        | Ok Create -> document None
        | Ok (Revise { id; expected_revision = (_ : int) }) -> document (Some id)
        | Error (_ : string) -> Keeper_call_destination.nowhere)
     | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
       Keeper_call_destination.nowhere)
  | Some Effect.Draft ->
    (match Keeper_artifact_draft.published_document args with
     | Some _ as id -> document id
     | None -> Keeper_call_destination.nowhere)
  | Some Effect.Discord_thread ->
    let channel =
      let open Result.Syntax in
      let* { Keeper_surface_thread.channel_id; _ } =
        Keeper_surface_thread.request_of_args args |> Result.map_error ignore
      in
      Keeper_surface_thread_tool.discord_thread_start_channel
        ~meta
        ?continuation_channel:continuation
        channel_id
      |> Result.map_error ignore
    in
    (match channel with
     | Ok channel_id -> Keeper_call_destination.discord ~base_path ~channel_id
     | Error () -> Keeper_call_destination.nowhere)
  | Some Effect.Speech -> Keeper_call_destination.speech ~keeper_name:meta.name
;;

let place ~config ~(meta : Keeper_meta_contract.keeper_meta) ~continuation ~tool_name ~input target
  : Keeper_call_destination.look
  =
  let base_path = config.Workspace.base_path and keeper_name = meta.name in
  match target.destination with
  | Delivery at -> Keeper_call_destination.post ~base_path ~keeper_name at
  | Slack_message { channel_id; message_ts = (_ : string) } ->
    Keeper_call_destination.slack ~keeper_name ~channel_id
  | Question asked -> Keeper_call_destination.question ~base_path ~keeper_name asked
  | Fixed ->
    fun () ->
      (match
         Keeper_tool_descriptor_resolution.validated_descriptor_and_input_for_tool_call
           ~tool_name
           ~input
       with
       | None | Some (Error _) -> None
       | Some (Ok (descriptor, args)) ->
         place_in_input ~base_path ~meta ~continuation descriptor args ())
;;
