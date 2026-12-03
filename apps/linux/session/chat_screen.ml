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

type history_read =
  | Latest
  | After_end
  | Earlier of string

type request =
  | Read_history of history_read
  | Send of { text : string }
  | Run of { record : Chat_operation.record; request : Stream_request.t; after_sign_in : Chat_operation.after_sign_in option }

type reply =
  | History of {
      read : history_read;
      page : (Keeper_chat_wire_t.keeper_chat_history_page, Masc_desktop_net.Server_reads.failure) result;
    }
  | Started of { request_id : string; text : string }
  | Send_refused of string
  | Event of { request_id : string; event : Operation_runner.event }
  | Store_failed of { request_id : string; problem : string }
  | Run_stopped of { request_id : string; problem : string }

type activity =
  | Idle
  | Saving of string
  | Running of string
  | Reloading_after_end

type t = {
  keeper : string;
  rows : Keeper_chat_wire_t.keeper_chat_history_row list;
  has_more : bool;
  next_cursor : string option;
  reading_earlier : string option;
  draft : string;
  sent_text : string option;
  live : Live_reply.t option;
  notice : notice option;
  activity : activity;
  saved : (Chat_operation.record * Stream_request.t) list;
  after_sign_in : (string * Chat_operation.after_sign_in) list;
}

let create ~keeper =
  ( {
      keeper;
      rows = [];
      has_more = false;
      next_cursor = None;
      reading_earlier = None;
      draft = "";
      sent_text = None;
      live = None;
      notice = None;
      activity = Idle;
      saved = [];
      after_sign_in = [];
    },
    [ Read_history Latest ] )

let sending t =
  match t.activity with
  | Idle -> false
  | Saving _ | Running _ | Reloading_after_end -> true

let can_load_earlier t = t.has_more && Option.is_none t.reading_earlier
let edit_draft t draft = { t with draft }

let send t =
  match (String.trim t.draft, t.activity) with
  | "", _ -> (t, [])
  | _, (Saving _ | Running _ | Reloading_after_end) -> (t, [])
  | trimmed, Idle -> ({ t with activity = Saving trimmed; draft = "" }, [ Send { text = trimmed } ])

let load_earlier t =
  match (t.next_cursor, t.reading_earlier) with
  | Some cursor, None -> ({ t with reading_earlier = Some cursor }, [ Read_history (Earlier cursor) ])
  | Some _, Some _ | None, (Some _ | None) -> (t, [])

(* The oldest saved message runs once the chat is idle. After sign-in the
   same screen goes on from what it showed, and the refusal is old news;
   otherwise the reply starts empty. *)
let run_next_saved t =
  match (t.activity, t.saved) with
  | Idle, ((record : Chat_operation.record), request) :: rest ->
    let after_sign_in = List.assoc_opt record.request_id t.after_sign_in in
    let live = match after_sign_in with Some _ -> t.live | None -> Some Live_reply.empty in
    let notice =
      match t.notice with
      | Some Token_refused -> None
      | ( Some (Read_failed _ | Not_saved _ | Store_failed _ | Record_unreadable _ | Interrupted _ | Ended _ | Run_stopped _)
        | None ) as notice ->
        notice
    in
    ( {
        t with
        saved = rest;
        after_sign_in = List.remove_assoc record.request_id t.after_sign_in;
        sent_text = request.message;
        live;
        notice;
        activity = Running record.request_id;
      },
      [ Run { record; request; after_sign_in } ] )
  | Idle, [] -> (t, [])
  | (Saving _ | Running _ | Reloading_after_end), _ -> (t, [])

let resume t (record : Chat_operation.record) =
  let running =
    match t.activity with
    | Running request_id -> request_id = record.request_id
    | Idle | Saving _ | Reloading_after_end -> false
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
  | Reload_history -> (t, [ Read_history Latest ])
  | Record_changed _ -> (t, [])
  | Sign_in resume ->
    ( {
        t with
        activity = Idle;
        after_sign_in = (request_id, resume) :: List.remove_assoc request_id t.after_sign_in;
        notice = Some Token_refused;
      },
      [] )
  | Ended ending ->
    let notice =
      match ending with
      | Finished -> without_interruption t.notice
      | Not_sent | Unconfirmed | Other_operation _ | Malformed _ -> Some (Ended ending)
    in
    ({ t with activity = Reloading_after_end; notice }, [ Read_history After_end ])
  | Interrupted why -> ({ t with notice = Some (Interrupted why) }, [])

let clear_read_failure t =
  match t.notice with
  | Some (Read_failed _) -> { t with notice = None }
  | None | Some (Not_saved _ | Store_failed _ | Record_unreadable _ | Token_refused
                | Interrupted _ | Ended _ | Run_stopped _) -> t

let with_latest t = function
  | Ok (page : Keeper_chat_wire_t.keeper_chat_history_page) ->
    clear_read_failure { t with rows = page.messages; has_more = page.has_more; next_cursor = page.next_cursor }
  | Error failure -> { t with notice = Some (Read_failed failure) }

let reads_current t = function
  | Latest -> true
  | After_end -> t.activity = Reloading_after_end
  | Earlier cursor -> t.reading_earlier = Some cursor && t.next_cursor = Some cursor

let handle t = function
  | History { read; page } when page = Error Masc_desktop_net.Server_reads.Token_refused ->
    let current = reads_current t read in
    (* The earlier read this screen waits on, refused after a newer page
       replaced the rows it was before: it is over, and sign-in does not ask
       it again, so the button comes back for the new cursor. *)
    let t = match read with
      | Earlier cursor when t.reading_earlier = Some cursor && t.next_cursor <> Some cursor ->
        { t with reading_earlier = None }
      | Earlier _ | Latest | After_end -> t
    in
    if current then ({ t with notice = Some (Read_failed Token_refused) }, [ Read_history read ]) else (t, [])
  | History { read = Latest; page } -> (with_latest t page, [])
  | History { read = After_end; page } -> (
    let t = with_latest t page in
    match t.activity with
    | Reloading_after_end ->
      (* The page holds the reply as rows; without it the live reply stays. *)
      let t =
        match page with
        | Ok _ -> { t with live = None; sent_text = None; activity = Idle }
        | Error _ -> { t with activity = Idle }
      in
      run_next_saved t
    | Idle | Saving _ | Running _ -> (t, []))
  | History { read = Earlier cursor; page = _ } when t.reading_earlier <> Some cursor ->
    (* An answer for an earlier read this screen no longer waits on. *)
    (t, [])
  | History { read = Earlier cursor; page } -> (
    let t = { t with reading_earlier = None } in
    match page with
    | Error failure -> ({ t with notice = Some (Read_failed failure) }, [])
    | Ok page ->
      (* A newer latest page may have replaced the rows the cursor was
         before; the page then belongs to nothing shown. *)
      if t.next_cursor = Some cursor then
        (clear_read_failure { t with rows = page.messages @ t.rows; has_more = page.has_more; next_cursor = page.next_cursor }, [])
      else (t, []))
  | Started { request_id; text } ->
    (* The worker saved the record and runs it. *)
    ({ t with activity = Running request_id; sent_text = Some text; live = Some Live_reply.empty; notice = None }, [])
  | Send_refused problem -> (
    let t = { t with notice = Some (Not_saved problem) } in
    match t.activity with
    | Saving text ->
      (* The text goes back to the entry unless the user typed anew. *)
      let draft = if t.draft = "" then text else t.draft in
      run_next_saved { t with activity = Idle; draft }
    | Idle | Running _ | Reloading_after_end -> (t, []))
  | Store_failed { problem; request_id = _ } -> ({ t with notice = Some (Store_failed problem) }, [])
  | Run_stopped { request_id; problem } -> (
    let t = { t with notice = Some (Run_stopped problem) } in
    match t.activity with
    | Running running when running = request_id -> run_next_saved { t with activity = Idle }
    | Running _ | Idle | Saving _ | Reloading_after_end -> (t, []))
  | Event { request_id; event } -> (
    match t.activity with
    | Running running when running = request_id -> handle_event t ~request_id event
    | Running _ | Idle | Saving _ | Reloading_after_end ->
      (* A run this screen no longer follows. *)
      (t, []))
