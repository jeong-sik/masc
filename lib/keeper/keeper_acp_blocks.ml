module Native = Runtime_native_tools
module Types = Agent_core.Types
module By_call = Map.Make (String)
module Call_ids = Set.Make (String)

module Call_pictures = Set.Make (struct
    (* Call id, media type and bytes. *)
    type t = string * string * string

    let compare = Stdlib.compare
  end)

type native_call =
  { index : int
  ; observation : Native.observation
  }

type notice =
  | Stream of Types.sse_event
  | Native_started of native_call
  | Native_ended of native_call * Native.completion

type writing =
  | Text
  | Thinking

type message =
  | Not_started
  | Streaming
  | Finished

type t =
  { opening : Types.sse_event
  ; message : message
  ; next_index : int
  ; writing : (writing * int) option (* one block at a time takes pieces *)
  ; own_calls : int By_call.t
  ; native_calls : native_call By_call.t
  ; unnamed_native_calls : native_call list
  ; ended_native_calls : Call_ids.t
  ; call_pictures : Call_pictures.t
  ; calls_rev : Yojson.Safe.t list
  }

let create ~message_id ~model =
  { opening = Types.MessageStart { id = message_id; model; usage = None }
  ; message = Not_started
  ; next_index = 0
  ; writing = None
  ; own_calls = By_call.empty
  ; native_calls = By_call.empty
  ; unnamed_native_calls = []
  ; ended_native_calls = Call_ids.empty
  ; call_pictures = Call_pictures.empty
  ; calls_rev = []
  }
;;

let calls_json t = `List (List.rev t.calls_rev)

(* ── Notices ──────────────────────────────────────────────────────────────── *)

let start ?tool_id ?tool_name ~content_type index =
  Stream (Types.ContentBlockStart { index; content_type; tool_id; tool_name })
;;

let delta index delta = Stream (Types.ContentBlockDelta { index; delta })
let stop index = Stream (Types.ContentBlockStop { index })
let end_of_call completion call = [ Native_ended (call, completion); stop call.index ]

(* ── Steps every move is made of ──────────────────────────────────────────── *)

let start_message t =
  match t.message with
  | Not_started -> { t with message = Streaming }, [ Stream t.opening ]
  | Streaming | Finished -> t, []
;;

let stop_writing t =
  match t.writing with
  | Some (_, index) -> { t with writing = None }, [ stop index ]
  | None -> t, []
;;

(* The index of a new block, with the notices that come before its start. *)
let make_room t =
  let t, opening = start_message t in
  let t, stopped = stop_writing t in
  { t with next_index = t.next_index + 1 }, t.next_index, opening @ stopped
;;

let take_native_calls t =
  let named = By_call.bindings t.native_calls in
  ( { t with
      native_calls = By_call.empty
    ; unnamed_native_calls = []
    ; ended_native_calls =
        List.fold_left (fun ended (id, _) -> Call_ids.add id ended) t.ended_native_calls named
    }
  , List.map snd named @ t.unnamed_native_calls )
;;

let agent_goes_on t =
  let t, calls = take_native_calls t in
  ( t
  , List.sort (fun a b -> Int.compare a.index b.index) calls
    |> List.concat_map (end_of_call Native.end_observed) )
;;

let while_streaming t move =
  match t.message with
  | Finished -> t, []
  | Not_started | Streaming -> move t
;;

(* ── What the host's agent says ───────────────────────────────────────────── *)

let write writing piece t =
  while_streaming t (fun t ->
    let t, ended = agent_goes_on t in
    let content_type, piece =
      match writing with
      | Text -> "text", Types.TextDelta piece
      | Thinking -> "thinking", Types.ThinkingDelta piece
    in
    let t, index, opened =
      match t.writing with
      | Some (open_writing, index) when open_writing = writing -> t, index, []
      | Some _ | None ->
        let t, index, before = make_room t in
        { t with writing = Some (writing, index) }, index, before @ [ start ~content_type index ]
    in
    t, ended @ opened @ [ delta index piece ])
;;

let picture (media : Runtime_acp_media.media_output) t =
  while_streaming t (fun t ->
    let t, ended = agent_goes_on t in
    let t, index, before = make_room t in
    let source = Llm_provider.Types.Base64 (Base64.encode_string media.data_bytes) in
    ( t
    , ended
      @ before
      @ [ start ~content_type:"image" index
        ; delta index (Types.MediaDelta { media_type = media.mime_type; source })
        ; stop index
        ] ))
;;

let picture_of_call ~call_id (media : Runtime_acp_media.media_output) t =
  let key = call_id, media.mime_type, media.data_bytes in
  if Call_pictures.mem key t.call_pictures
  then t, []
  else picture media { t with call_pictures = Call_pictures.add key t.call_pictures }
;;

(* ── Calls the host runs itself ───────────────────────────────────────────── *)

let native_ended ~call_id completion t =
  while_streaming t (fun t ->
    match By_call.find_opt call_id t.native_calls with
    | None -> t, []
    | Some call ->
      ( { t with
          native_calls = By_call.remove call_id t.native_calls
        ; ended_native_calls = Call_ids.add call_id t.ended_native_calls
        }
      , end_of_call completion call ))
;;

let open_native_call ~call_id ~tool_name ~arguments ~observation t =
  let t, index, before = make_room t in
  let call = { index; observation } in
  let entry =
    `Assoc
      [ "call_id", `String call_id
      ; "tool_name", `String tool_name
      ; "origin", `String "native"
      ; "arguments", arguments
      ]
  in
  ( { t with calls_rev = entry :: t.calls_rev }
  , call
  , before
    @ [ Native_started call
      ; start
          index
          ~content_type:Native.stream_content_type
          ?tool_id:(Native.call_id observation)
          ?tool_name:observation.tool_name
      ] )
;;

let native_reported ~call_id ~tool_name ~arguments ~observation ~completion t =
  while_streaming t (fun t ->
    let end_if_over t =
      match completion with
      | Some completion -> native_ended ~call_id completion t
      | None -> t, []
    in
    if By_call.mem call_id t.native_calls || Call_ids.mem call_id t.ended_native_calls
    then end_if_over t
    else (
      let t, call, opened = open_native_call ~call_id ~tool_name ~arguments ~observation t in
      match call_id, completion with
      | "", Some completion -> t, opened @ end_of_call completion call
      | "", None -> { t with unnamed_native_calls = call :: t.unnamed_native_calls }, opened
      | _, (Some _ | None) ->
        let t, ended =
          end_if_over { t with native_calls = By_call.add call_id call t.native_calls }
        in
        t, opened @ ended))
;;

(* ── Calls of the Keeper's tools ──────────────────────────────────────────── *)

let open_own_call ~call_id ~tool_name ~arguments t =
  match t.message with
  | Finished -> None
  | (Not_started | Streaming) when By_call.mem call_id t.own_calls -> None
  | Not_started | Streaming ->
    let t, index, before = make_room t in
    let entry =
      `Assoc
        [ "call_id", `String call_id; "tool_name", `String tool_name; "arguments", arguments ]
    in
    Some
      ( { t with
          own_calls = By_call.add call_id index t.own_calls
        ; calls_rev = entry :: t.calls_rev
        }
      , before
        @ [ start ~content_type:"tool_use" ~tool_id:call_id ~tool_name index
          ; delta index (Types.InputJsonSnapshot (Yojson.Safe.to_string arguments))
          ]
      , index )
;;

let end_own_call ~call_id t =
  By_call.find_opt call_id t.own_calls
  |> Option.map (fun index ->
    while_streaming
      { t with own_calls = By_call.remove call_id t.own_calls }
      (fun t -> t, [ stop index ]))
;;

(* ── The end ──────────────────────────────────────────────────────────────── *)

let finish ~stop_reason ~usage t =
  while_streaming t (fun t ->
    let t, opening = start_message t in
    let t, stopped = stop_writing t in
    let t, native_calls = take_native_calls t in
    let open_calls =
      List.map (fun (_, index) -> index, [ stop index ]) (By_call.bindings t.own_calls)
      @ List.map (fun call -> call.index, end_of_call Native.end_observed call) native_calls
      |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
      |> List.concat_map snd
    in
    let usage = Option.map Types.delta_usage_of_api_usage usage in
    ( { t with message = Finished }
    , opening
      @ stopped
      @ open_calls
      @ [ Stream (Types.MessageDelta { stop_reason = Some stop_reason; usage })
        ; Stream Types.MessageStop
        ] ))
;;
