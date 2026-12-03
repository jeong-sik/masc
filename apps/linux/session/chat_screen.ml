open Masc_desktop_chat

type notice =
  | Read_failed of Masc_desktop_net.Server_reads.failure
  | Not_saved of string
  | Store_failed of string
  | Record_unreadable of string
  | Token_refused
  | Interrupted of Chat_operation.interruption
  | Ended of Chat_operation.ending
  | Run_stopped of string

type request =
  | Read_history of { cursor : string option }
  | Send of { text : string }
  | Run of { record : Chat_operation.record; request : Stream_request.t; shown : Chat_operation.shown option }

type reply =
  | History of {
      cursor : string option;
      page : (Keeper_chat_wire_t.keeper_chat_history_page, Masc_desktop_net.Server_reads.failure) result;
    }
  | Started of { request_id : string; text : string }
  | Send_refused of string
  | Event of { request_id : string; event : Operation_runner.event }
  | Store_failed of { request_id : string; problem : string }
  | Run_stopped of { request_id : string; problem : string }

type activity =
  | Idle
  | Saving
  | Running of string
  | Reloading_after_end

type t = {
  keeper : string;
  rows : Keeper_chat_wire_t.keeper_chat_history_row list;
  has_more : bool;
  next_cursor : string option;
  sent_text : string option;
  live : Live_reply.t option;
  notice : notice option;
  activity : activity;
  saved : (Chat_operation.record * Stream_request.t) list;
  shown_at_sign_in : (string * Chat_operation.shown) list;
}

let create ~keeper =
  ( {
      keeper;
      rows = [];
      has_more = false;
      next_cursor = None;
      sent_text = None;
      live = None;
      notice = None;
      activity = Idle;
      saved = [];
      shown_at_sign_in = [];
    },
    [ Read_history { cursor = None } ] )

let sending t =
  match t.activity with
  | Idle -> false
  | Saving | Running _ | Reloading_after_end -> true

let send t text =
  match (String.trim text, t.activity) with
  | "", _ -> (t, [])
  | _, (Saving | Running _ | Reloading_after_end) -> (t, [])
  | trimmed, Idle -> ({ t with activity = Saving }, [ Send { text = trimmed } ])

let load_earlier t =
  match t.next_cursor with
  | Some cursor -> (t, [ Read_history { cursor = Some cursor } ])
  | None -> (t, [])

(* The oldest saved message runs once the chat is idle. After sign-in the
   same screen goes on from what it showed; otherwise the reply starts
   empty. *)
let run_next_saved t =
  match (t.activity, t.saved) with
  | Idle, ((record : Chat_operation.record), request) :: rest ->
    let shown = List.assoc_opt record.request_id t.shown_at_sign_in in
    let live = match shown with Some _ -> t.live | None -> Some Live_reply.empty in
    ( {
        t with
        saved = rest;
        shown_at_sign_in = List.remove_assoc record.request_id t.shown_at_sign_in;
        sent_text = request.message;
        live;
        activity = Running record.request_id;
      },
      [ Run { record; request; shown } ] )
  | Idle, [] -> (t, [])
  | (Saving | Running _ | Reloading_after_end), _ -> (t, [])

let resume t (record : Chat_operation.record) =
  let running =
    match t.activity with
    | Running request_id -> request_id = record.request_id
    | Idle | Saving | Reloading_after_end -> false
  in
  let waiting = List.exists (fun ((saved : Chat_operation.record), _) -> saved.request_id = record.request_id) t.saved in
  if running || waiting then (t, [])
  else
    match Stream_request.of_body record.body with
    | Error message -> ({ t with notice = Some (Record_unreadable message) }, [])
    | Ok request -> run_next_saved { t with saved = t.saved @ [ (record, request) ] }

let without_interruption = function
  | Some (Interrupted _) -> None
  | ( Some (Read_failed _ | Not_saved _ | Store_failed _ | Record_unreadable _ | Token_refused | Ended _ | Run_stopped _)
    | None ) as
    notice ->
    notice

let handle_event t ~request_id (event : Operation_runner.event) =
  match event with
  | Show frame ->
    (* A frame means the stream is back. *)
    ( { t with live = Option.map (fun live -> Live_reply.apply live frame) t.live; notice = without_interruption t.notice },
      [] )
  | Reload_history -> (t, [ Read_history { cursor = None } ])
  | Record_changed _ -> (t, [])
  | Sign_in shown ->
    ( {
        t with
        activity = Idle;
        shown_at_sign_in = (request_id, shown) :: List.remove_assoc request_id t.shown_at_sign_in;
        notice = Some Token_refused;
      },
      [] )
  | Ended ending ->
    let notice =
      match ending with
      | Finished -> without_interruption t.notice
      | Not_sent | Unconfirmed | Other_operation _ | Malformed _ -> Some (Ended ending)
    in
    ({ t with activity = Reloading_after_end; notice }, [ Read_history { cursor = None } ])
  | Interrupted why -> ({ t with notice = Some (Interrupted why) }, [])

let handle t = function
  | History { cursor = None; page } -> (
    let t =
      match page with
      | Ok page -> { t with rows = page.messages; has_more = page.has_more; next_cursor = page.next_cursor }
      | Error failure -> { t with notice = Some (Read_failed failure) }
    in
    match t.activity with
    | Reloading_after_end ->
      (* The page holds the reply as rows; without it the live reply stays. *)
      let t =
        match page with
        | Ok _ -> { t with live = None; sent_text = None; activity = Idle }
        | Error _ -> { t with activity = Idle }
      in
      run_next_saved t
    | Idle | Saving | Running _ -> (t, []))
  | History { cursor = Some _; page = Ok page } ->
    ({ t with rows = page.messages @ t.rows; has_more = page.has_more; next_cursor = page.next_cursor }, [])
  | History { cursor = Some _; page = Error failure } -> ({ t with notice = Some (Read_failed failure) }, [])
  | Started { request_id; text } ->
    (* The worker saved the record and runs it. *)
    ({ t with activity = Running request_id; sent_text = Some text; live = Some Live_reply.empty; notice = None }, [])
  | Send_refused problem -> ({ t with activity = Idle; notice = Some (Not_saved problem) }, [])
  | Store_failed { problem; request_id = _ } -> ({ t with notice = Some (Store_failed problem) }, [])
  | Run_stopped { request_id; problem } -> (
    let t = { t with notice = Some (Run_stopped problem) } in
    match t.activity with
    | Running running when running = request_id -> run_next_saved { t with activity = Idle }
    | Running _ | Idle | Saving | Reloading_after_end -> (t, []))
  | Event { request_id; event } -> (
    match t.activity with
    | Running running when running = request_id -> handle_event t ~request_id event
    | Running _ | Idle | Saving | Reloading_after_end ->
      (* A run this screen no longer follows. *)
      (t, []))
