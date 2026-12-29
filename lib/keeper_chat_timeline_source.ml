(* Keeper-aware bridge that reads the keeper chat store and projects it into
   the tool timeline's neutral [Tool_agent_timeline.chat_line] (task-1647).

   This lives outside the tool surface on purpose: the tool timeline must not
   reference the keeper subsystem, so the keeper -> tool direction is
   inverted here. A caller passes
   [lines_for ~base_dir ~keeper_name] as [Tool_agent_timeline.build_timeline]'s
   [load_chat] reader.

   Tool lines are dropped — tool activity is already surfaced by the timeline's
   [tool.called] source, so re-emitting the chat store's tool rows would
   double-count. *)
let chat_store_keeper_name raw = String.trim raw

let project (m : Keeper_chat_store.chat_message) =
  let line cl_role =
    {
      Tool_agent_timeline.cl_role;
      cl_content = m.content;
      cl_ts = m.ts;
      cl_connector = Option.map Surface_ref.lane_label m.surface;
      cl_conversation_id = m.conversation_id;
    }
  in
  match m.role with
  | Keeper_chat_store.Role.Tool | Keeper_chat_store.Role.System
  | Keeper_chat_store.Role.Request_failure -> None
  | Keeper_chat_store.Role.User -> Some (line Tool_agent_timeline.Chat_user)
  | Keeper_chat_store.Role.Assistant ->
      (* The Keeper's account sent an operator's reply, but the
         words are the operator's. *)
      let operator_reply =
        Option.fold ~none:false
          ~some:(fun (p : Keeper_chat_delivery_identity.delivery_provenance) ->
            Keeper_chat_delivery_identity.is_operator_reply p.delivery_key)
          m.delivery_provenance
      in
      Some
        (line
           (if operator_reply then Tool_agent_timeline.Chat_operator_reply
            else Tool_agent_timeline.Chat_assistant))
;;

let failure : Keeper_chat_history_page.error -> Tool_agent_timeline.chat_failure = function
  | Invalid_cursor _ -> Invalid_cursor
  | Stale_cursor -> Stale_cursor
  | Invalid_row _ -> Invalid_row
  | Row_exceeds_window -> Row_exceeds_window
  | Io_error _ -> Io_error
;;

let lines_for ~base_dir ~keeper_name ~since ~until ~limit =
  let keeper_name = chat_store_keeper_name keeper_name in
  let rec collect cursor pages count lines =
    let finish stop = Tool_agent_timeline.Read { lines; pages; stop } in
    (* Keep damage before the requested tail out of the first page. When
       secondary rows displace the requested lines, use full pages to avoid
       a read per tool row on small requests. *)
    let max_total = if pages = 0 then Some limit else None in
    match Keeper_chat_store.load_history_page_result ~base_dir ~keeper_name ?cursor ?max_total () with
    | Error error -> finish (Read_failed (failure error))
    | Ok { history_messages; next_cursor } ->
      let batch =
        history_messages
        |> Keeper_chat_store.conversation_rows
        |> List.filter_map (fun (m : Keeper_chat_store.chat_message) ->
             if m.ts >= since && m.ts <= until then project m else None)
      in
      (* The cursor moves by file offset. Equal timestamps may straddle a
         page and a late row can carry an earlier timestamp. *)
      let lines = batch @ lines in
      let count = count + List.length batch and pages = pages + 1 in
      match next_cursor with
      | None -> Tool_agent_timeline.Read { lines; pages; stop = Exhausted }
      | Some _ when count >= limit ->
        Tool_agent_timeline.Read { lines; pages; stop = More_history }
      | Some _ -> collect next_cursor pages count lines
  in
  collect None 0 0 []
;;

let same_keeper_identity left right =
  String.equal (String.trim left) (String.trim right)

let lines_for_self ~base_dir ~caller_keeper_name ~agent_name ~since ~until ~limit =
  if same_keeper_identity caller_keeper_name agent_name then
    lines_for ~base_dir ~keeper_name:agent_name ~since ~until ~limit
  else Tool_agent_timeline.Out_of_scope
