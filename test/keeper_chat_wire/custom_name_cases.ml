(* One fixture per CUSTOM name, cut from the frames the server's projection
   writes (RFC-agui-1-0-conformance D1). [source] takes a name and gives the
   journal events, after a turn's Run_started, whose projection carries it,
   so each fixture value is the server's own and not a copy of it. A name
   added to the ATD fails this match until it has its events.
   The projection reads attachment meta from the store under [base_path], as
   the live and replay paths do; masc.KEEPER_ATTACHMENT names an attachment
   put there first, and a frame without the store's meta fails the case.
   masc.MASC_EVENT belongs to the /ag-ui/events stream: its frame is that
   endpoint's builder's for a bus delivery, not a journal's projection.
   masc.KEEPER_INPUT_PART_SKIPPED and masc.KEEPER_RESTORE_FAILED belong to the
   RunAgentInput route: their frames are the Ag_ui builders that route calls. *)

module E = Masc.Keeper_chat_events
module W = Keeper_chat_wire.Keeper_chat_wire_t
module Projection = Server_keeper_chat_agui_projection
open Custom_name_sources
open Result.Syntax

(* The CUSTOM a frame is, if it is one. *)
let custom_of (event : Ag_ui.event) =
  match (event :> W.frame) with
  | Custom custom -> Some custom
  | Run_started _ | Run_finished _ | Run_error _ | Text_message_start _
  | Text_message_content _ | Text_message_end _ | Reasoning_start _
  | Reasoning_message_start _ | Reasoning_message_content _ | Reasoning_message_end _
  | Reasoning_end _ | Tool_call_start _ | Tool_call_args _ | Tool_call_end _
  | Messages_snapshot _ -> None

let carries (name : W.custom_name) event =
  Option.fold ~none:false ~some:(fun (custom : W.custom) -> custom.name = name) (custom_of event)

(* The frames a fresh projection writes for [events], at journal seqs
   from 1. *)
let project ~base_path events =
  let _, _, frames =
    List.fold_left
      (fun (state, seq, frames) event ->
        let state, projected =
          Projection.project ~base_path ~seq ~timestamp ~redact_text:Fun.id state event
        in
        state, seq + 1, frames @ List.map snd projected)
      (Projection.initial, 1, [])
      events
  in
  frames

let in_turn events = E.Run_started { run_id; thread_id = Agui_frame_cases.thread } :: events

let has_store_meta event =
  match custom_of event with
  | Some { value = `Assoc fields; _ } -> List.mem_assoc "sha256" fields
  | Some _ | None -> false

(* The first of [frames] that carries [name] and, for an attachment in the
   store, the store's meta. *)
let carried ~label ~stored name frames =
  match List.find_opt (carries name) frames with
  | None -> Error (Printf.sprintf "%s: its source writes no frame that carries it" label)
  | Some frame ->
    if stored && not (has_store_meta frame) then
      Error (Printf.sprintf "%s: the frame has no store meta (no sha256)" label)
    else Ok frame

(* The first frame that carries [name], or why there is none. *)
let case ~base_path ~json_name (name : W.custom_name) : (string * Ag_ui.event, string) result =
  let* source = source ~base_path name in
  let* frame =
    match source with
    | Journal events -> carried ~label:json_name ~stored:false name (project ~base_path (in_turn events))
    | Stored events -> carried ~label:json_name ~stored:true name (project ~base_path (in_turn events))
    | Delivered delivery ->
      carried ~label:json_name ~stored:false name
        [ Server_mcp_transport_http_agui.For_testing.masc_event_of_delivery delivery ]
    | Built frame -> carried ~label:json_name ~stored:false name [ frame ]
  in
  Ok ("projected " ^ json_name, frame)

(* An attachment emitted before any turn: the projection has no run, so the
   frame's metadata has no runId. *)
let before_run_started ~base_path : (string * Ag_ui.event, string) result =
  let label = "projected masc.KEEPER_ATTACHMENT before RUN_STARTED (no run_id)" in
  let* attachment = stored_attachment ~base_path in
  let* frame = carried ~label ~stored:true Keeper_attachment (project ~base_path [ attachment ]) in
  match custom_of frame with
  | Some { metadata = { masc = { run_id = None; _ } }; _ } -> Ok (label, frame)
  | Some { metadata = { masc = { run_id = Some run; _ } }; _ } ->
    Error (Printf.sprintf "%s: the frame names run %s" label run)
  | None -> Error (label ^ ": the frame is not a CUSTOM")

(* A fresh directory for the attachment store, removed after [f]. *)
let with_base_path f =
  let base_path = Filename.temp_dir "agui-frames-" "" in
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path)
    else Sys.remove path
  in
  Fun.protect ~finally:(fun () -> remove base_path) (fun () -> f base_path)
