(* The server's SSE fixtures under apps/fixtures/keeper_chat: agui_frames.sse
   (one of each frame kind) and agui_responses/*.sse (whole Keeper chat
   responses: RUN_STARTED, the journal frames with their positions, and the
   frames that close the run). The test runs in
   _build/default/apps/linux/chat/test. *)

open Masc_desktop_chat

let directory = "../../../fixtures/keeper_chat"
let responses_directory = Filename.concat directory "agui_responses"

let read path = In_channel.with_open_bin path In_channel.input_all

(** The recorded Keeper chat responses: file name and bytes, by name. *)
let responses () =
  Sys.readdir responses_directory
  |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".sse")
  |> List.sort String.compare
  |> List.map (fun name -> (name, read (Filename.concat responses_directory name)))

(** Every SSE fixture: the frame list and the responses. *)
let all () =
  ("agui_frames.sse", read (Filename.concat directory "agui_frames.sse"))
  :: responses ()

let response name =
  match List.assoc_opt name (responses ()) with
  | Some bytes -> bytes
  | None -> Alcotest.failf "no response fixture %s" name

let stream_error_message = function
  | Received_frame.Bad_position id -> "bad position " ^ id
  | Received_frame.Bad_frame message -> "bad frame: " ^ message

(** The frames of one fixture; a test fails on the first event that is not one. *)
let frames ~name bytes =
  Sse.feed (Sse.create ()) bytes
  |> List.mapi (fun index event ->
         match Received_frame.of_event event with
         | Ok (Frame received) -> received
         | Ok (Unrecognized { name = Kind unknown | Custom_name unknown; _ }) ->
           Alcotest.failf "%s event %d: unrecognized %s" name index unknown
         | Error error ->
           Alcotest.failf "%s event %d: %s" name index (stream_error_message error))
