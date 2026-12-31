(* See the interface. *)

module B = Browser_lane
module Action = Browser_lane.Action
module Workflow = Browser_lane.Native_workflow
module Host = Browser_addon_host

type page =
  { url : string
  ; title : string
  ; text : string
  ; truncated : bool
  }

type failure =
  | No_browser of string
  | Not_loaded of string

type outcome =
  | Seen of page
  | Not_listed
  | Left_the_sites of string
  | Failed of failure

let look ~sites browse address =
  let on_a_site address =
    match Url_host.of_http address with
    | Ok host -> List.exists (Url_host.equal host) sites
    | Error (_ : string) -> false
  in
  if not (on_a_site address)
  then Not_listed
  else (
    match browse address with
    | Error failure -> Failed failure
    | Ok page when on_a_site page.url -> Seen page
    | Ok page -> Left_the_sites page.url)
;;

type session =
  { browse : string -> (page, failure) result
  ; finish : unit -> unit
  }

let failure_of_result result =
  let detail = Tool_result.message result in
  match Tool_result.failure_class result with
  | Some Tool_result.Dependency_unavailable -> No_browser detail
  | Some
      ( Tool_result.Policy_rejection
      | Tool_result.Runtime_failure
      | Tool_result.Workflow_rejection
      | Tool_result.Operator_cancelled )
  | None -> Not_loaded detail
;;

let field name data =
  match (data : Yojson.Safe.t) with
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let page_of_data data =
  match field "url" data, field "title" data, field "snapshot" data, field "truncated" data with
  | Some (`String url), Some (`String title), Some (`String text), Some (`Bool truncated) ->
    Ok { url; title; text; truncated }
  | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
    Error (Not_loaded "the browser answered without the page's address, title or text")
;;

let max_chars = Browser_page_script.default_text_chars

(* Pages that write themselves after they have loaded are read once they are at
   rest. One that went on to another address meanwhile is not where the wait
   was asked for, so it is read as it stands. *)
let read command ~tab_id ~url =
  let at_rest =
    command
      (B.Page_native_workflow
         { Workflow.tab_id
         ; expected_url = url
         ; steps =
             [ { Workflow.action = Workflow.Wait_for_quiet Workflow.longest_quiet_wait_ms
               ; options = None
               }
             ]
         ; snapshot_scope = Workflow.Full_page
         ; max_chars
         })
  in
  let answered =
    match at_rest with
    | Ok (_ : Yojson.Safe.t) -> at_rest
    | Error (_ : failure) ->
      command (B.Page_snapshot { tab_id; max_chars; scope = B.Snapshot_full_page })
  in
  Result.bind answered page_of_data
;;

let open_and_read command url =
  Result.bind (command (B.Page_act (Action.Open_tab url))) (fun opened ->
    match field "tabId" opened, field "url" opened with
    | Some (`Int tab_id), landed ->
      let url =
        match landed with
        | Some (`String landed) -> landed
        | Some _ | None -> url
      in
      let page = read command ~tab_id ~url in
      (* One that does not close goes with the task space. *)
      ignore
        (command (B.Page_act (Action.On_tab { tab_id; interaction = Action.Close_tab }))
         : (Yojson.Safe.t, failure) result);
      page
    | (None | Some _), (None | Some _) ->
      Error (Not_loaded "the browser did not say which page it opened"))
;;

(* A walk that a starting server takes up again can ask before the browser's
   worker is up. *)
let await_browser ~config =
  match Eio_context.get_clock_opt () with
  | None -> ()
  | Some clock ->
    (match
       Eio.Time.with_timeout clock B.default_timeout_sec (fun () ->
         Lane_addon_ego_space.await_ego_installations_settled ~config
           ~backends:[ B.Backend.Masc ];
         Ok ())
     with
     | Ok () | Error `Timeout -> ())
;;

let own_browser_serves ~config ~access =
  List.exists
    (fun (service : Lane_addon_browser_service.browser_service) ->
       match service.backend with
       | B.Backend.Masc -> true
       | B.Backend.Ego -> false)
    (Lane_addon_browser_service.browser_services ~config ~access)
;;

let session ~config ~keeper ~space =
  let access = Lane_addon_sources.Keeper keeper in
  let principal = Lane_addon_call_context.Keeper keeper in
  let reserved =
    List.map (fun (schema : Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas
  in
  let command client verb =
    match Host.connect ~config ~access ~principal ~reserved with
    | Error error ->
      Error (failure_of_result (Host.error_result ~start_time:(Tool_timing.start ()) error))
    | Ok host ->
      Host.issue host ~preference:(Browser_selection.Exact (B.Live_route (Some client))) verb
      |> Result.map (fun (receipt : Host.receipt) -> receipt.data)
      |> Result.map_error failure_of_result
  in
  let end_space client =
    command client (B.Page_act (Action.Control (Action.Finish_space (Action.Keep_labels []))))
  in
  let open_space () =
    await_browser ~config;
    let absent = Error (No_browser "MASC's own browser is not connected") in
    if not (own_browser_serves ~config ~access)
    then absent
    else (
      match Host.open_space ~config ~access ~principal ~reserved ~name:space ~profile:None with
      | Error (Host.Space_refused detail | Host.Space_unavailable detail | Host.Space_failed detail)
        -> Error (No_browser detail)
      | Ok { Host.client; already_open = _; profile = _ } ->
        (match client.browser with
         | B.Masc_browser -> Ok client.client_id
         (* MASC's own browser left since it was seen above. A walk does not
            use the browser a person uses. *)
         | B.Ego_lite ->
           ignore (end_space client.client_id : (Yojson.Safe.t, failure) result);
           absent))
  in
  let opening = Eio.Mutex.create () in
  let connected = ref None in
  let used = ref false in
  let connection () =
    Eio.Mutex.use_ro opening (fun () ->
      match !connected with
      | Some client -> Ok client
      | None ->
        Result.map
          (fun client ->
             connected := Some client;
             used := true;
             client)
          (open_space ()))
  in
  (* The next look opens the space again by its name. *)
  let forget client =
    match !connected with
    | Some current
      when String.equal (B.client_id_to_string current) (B.client_id_to_string client) ->
      connected := None
    | Some (_ : B.client_id) | None -> ()
  in
  let browse url =
    Result.bind (connection ()) (fun client ->
      let answer = open_and_read (command client) url in
      (match answer with
       | Error (No_browser (_ : string)) -> forget client
       | Ok (_ : page) | Error (Not_loaded (_ : string)) -> ());
      answer)
  in
  let finish () =
    if !used
    then (
      match Result.bind (connection ()) end_space with
      | Ok (_ : Yojson.Safe.t) -> ()
      | Error (No_browser detail | Not_loaded detail) ->
        Log.Keeper.warn "patch walk: the browser task space %S was left open: %s" space detail)
  in
  { browse; finish }
;;
