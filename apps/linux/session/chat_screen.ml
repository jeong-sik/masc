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

type history_request = { id : int; page_kind : history_read }

type request =
  | Read_history of history_request
  | Send of { text : string }
  | Run of { record : Chat_operation.record; request : Stream_request.t; after_sign_in : Chat_operation.after_sign_in option }

type reply =
  | History of {
      read : history_request;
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
  last_read_id : int;
  newest_read : history_request option;
  earlier_read : history_request option;
  draft : string;
  sent_text : string option;
  live : Live_reply.t option;
  notice : notice option;
  activity : activity;
  saved : (Chat_operation.record * Stream_request.t) list;
  after_sign_in : (string * Chat_operation.after_sign_in) list;
}

let issue_read t page_kind =
  let id = t.last_read_id + 1 in
  let read = { id; page_kind } in
  let t = match page_kind with
    | Latest | After_end -> { t with last_read_id = id; newest_read = Some read }
    | Earlier _ -> { t with last_read_id = id; earlier_read = Some read }
  in
  (t, [ Read_history read ])

let reconnect t =
  let reissue t = function
    | None -> (t, [])
    | Some read -> issue_read t read.page_kind
  in
  let t, newest = reissue t t.newest_read in
  let t, earlier = reissue t t.earlier_read in
  (t, newest @ earlier)

let create ~keeper =
  issue_read {
      keeper;
      rows = [];
      has_more = false;
      next_cursor = None;
      last_read_id = 0;
      newest_read = None;
      earlier_read = None;
      draft = "";
      sent_text = None;
      live = None;
      notice = None;
      activity = Idle;
      saved = [];
      after_sign_in = [];
    } Latest

let sending t =
  match t.activity with
  | Idle -> false
  | Saving _ | Running _ | Reloading_after_end -> true

let can_load_earlier t = t.has_more && Option.is_none t.earlier_read
let edit_draft t draft = { t with draft }

let send t =
  match (String.trim t.draft, t.activity) with
  | "", _ -> (t, [])
  | _, (Saving _ | Running _ | Reloading_after_end) -> (t, [])
  | trimmed, Idle -> ({ t with activity = Saving trimmed; draft = "" }, [ Send { text = trimmed } ])

let load_earlier t =
  match (t.next_cursor, t.earlier_read) with
  | Some cursor, None -> issue_read t (Earlier cursor)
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
  | Reload_history -> issue_read t Latest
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
    issue_read { t with activity = Reloading_after_end; notice } After_end
  | Interrupted why -> ({ t with notice = Some (Interrupted why) }, [])

let clear_read_failure t =
  match t.notice with
  | Some (Read_failed _) -> { t with notice = None }
  | None | Some (Not_saved _ | Store_failed _ | Record_unreadable _ | Token_refused
                | Interrupted _ | Ended _ | Run_stopped _) -> t

let with_latest t = function
  | Ok (page : Keeper_chat_wire_t.keeper_chat_history_page) ->
    let earlier_read = Option.bind t.earlier_read (fun read ->
      match read.page_kind with
      | Earlier cursor when Some cursor = page.next_cursor -> Some read
      | Earlier _ | Latest | After_end -> None)
    in
    clear_read_failure { t with rows = page.messages; has_more = page.has_more; next_cursor = page.next_cursor; earlier_read }
  | Error failure -> { t with notice = Some (Read_failed failure) }

let reads_current t read =
  match read.page_kind with
  | Latest | After_end -> t.newest_read = Some read
  | Earlier _ -> t.earlier_read = Some read

let handle t = function
  | History { read; page = _ } when not (reads_current t read) -> (t, [])
  | History { read = _; page } when page = Error Masc_desktop_net.Server_reads.Token_refused ->
    (* The app is identifying again. Keep the logical read so reconnect
       assigns it a new ID with the renewed credential. *)
    ({ t with notice = Some (Read_failed Token_refused) }, [])
  | History { read = { page_kind = Latest; _ }; page } ->
    (with_latest { t with newest_read = None } page, [])
  | History { read = { page_kind = After_end; _ }; page } ->
    let t = with_latest { t with newest_read = None; activity = Idle } page in
    (* The page holds the reply as rows; without it the live reply stays. *)
    let t = match page with Ok _ -> { t with live = None; sent_text = None } | Error _ -> t in
    run_next_saved t
  | History { read = { page_kind = Earlier _; _ }; page } -> (
    let t = { t with earlier_read = None } in
    match page with
    | Error failure -> ({ t with notice = Some (Read_failed failure) }, [])
    | Ok page ->
      (clear_read_failure { t with rows = page.messages @ t.rows; has_more = page.has_more; next_cursor = page.next_cursor }, []))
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
