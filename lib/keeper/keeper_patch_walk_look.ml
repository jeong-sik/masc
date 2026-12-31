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
  ; still_loading : bool
  }

type landing =
  | Page of page
  | Elsewhere of Url_host.t

type failure =
  | No_browser of string
  | Not_loaded of string

type outcome =
  | Seen of page
  | Not_listed
  | Left_the_sites of Url_host.t
  | Failed of failure

let look ~sites browse address =
  let listed host = List.exists (Url_host.equal host) sites in
  match Url_host.of_http address with
  | Error (_ : string) -> Not_listed
  | Ok host when not (listed host) -> Not_listed
  | Ok (_ : Url_host.t) ->
    (match browse address with
     | Error failure -> Failed failure
     | Ok (Elsewhere host) -> Left_the_sites host
     | Ok (Page page) ->
       (match Url_host.of_http page.url with
        | Ok host when listed host -> Seen page
        | Ok host -> Left_the_sites host
        | Error (_ : string) -> Failed (Not_loaded "the browser shows no web page there")))
;;

type session =
  { ready : unit -> unit
  ; browse : string -> (landing, failure) result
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

(* The host that the browser kept a page from. *)
let elsewhere data =
  match field "leftFor" data with
  | None -> None
  | Some (`String host) ->
    Some (Result.map_error (fun detail -> Not_loaded detail) (Url_host.of_name host))
  | Some _ -> Some (Error (Not_loaded "the browser named no host that the page left for"))
;;

let page_of_data data =
  match field "url" data, field "title" data, field "text" data, field "truncated" data with
  | Some (`String url), Some (`String title), Some (`String text), Some (`Bool truncated) ->
    (* A page that has arrived says nothing of it. *)
    (match field "documentLoading" data with
     | None -> Ok (Page { url; title; text; truncated; still_loading = false })
     | Some (`Bool still_loading) -> Ok (Page { url; title; text; truncated; still_loading })
     | Some _ ->
       Error (Not_loaded "the browser did not say readably whether the page was still loading"))
  | (None | Some _), (None | Some _), (None | Some _), (None | Some _) ->
    Error (Not_loaded "the browser answered without the page's address, title or text")
;;

let max_chars = Browser_page_script.default_text_chars

(* Pages that write themselves after they have loaded are read once they are at
   rest. A wait that failed is no reason not to read: the page went on to
   another address, or it still moves. The read is one step in the page, so
   its address and its words are of one document, and a frame of another site
   is not in them. By then the page can have wanted to go to another host. *)
let read command ~tab_id ~url =
  ignore
    (command (B.Page_native_workflow (Workflow.wait_until_quiet ~tab_id ~expected_url:url))
     : (Yojson.Safe.t, failure) result);
  Result.bind
    (command (B.Page_read { tab_id = Some tab_id; max_chars = Some max_chars; links = true }))
    (fun data ->
       match elsewhere data with
       | Some host -> Result.map (fun host -> Elsewhere host) host
       | None -> page_of_data data)
;;

let open_and_read command ~sites url =
  let reach = Action.Only_hosts (List.map Url_host.to_string sites) in
  Result.bind (command (B.Page_act (Action.Open_tab { url; reach }))) (fun opened ->
    match field "tabId" opened, field "url" opened with
    | Some (`Int tab_id), landed ->
      let url =
        match landed with
        | Some (`String landed) -> landed
        | Some _ | None -> url
      in
      let page =
        match elsewhere opened with
        | Some host -> Result.map (fun host -> Elsewhere host) host
        | None -> read command ~tab_id ~url
      in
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

let session ~config ~keeper ~space ~sites =
  let access = Lane_addon_sources.Keeper keeper in
  let principal = Lane_addon_call_context.Keeper keeper in
  let reserved =
    List.map (fun (schema : Masc_domain.tool_schema) -> schema.name) Config.raw_all_tool_schemas
  in
  let command (space : Host.opened_space) verb =
    match Host.connect ~config ~access ~principal ~reserved with
    | Error error ->
      Error (failure_of_result (Host.error_result ~start_time:(Tool_timing.start ()) error))
    | Ok host ->
      Host.issue host ~preference:(Browser_selection.Exact (B.Live_route (Some space.client.client_id))) verb
      |> Result.map (fun (receipt : Host.receipt) -> receipt.data)
      |> Result.map_error failure_of_result
  in
  let end_space space =
    let ended =
      command space (B.Page_act (Action.Control (Action.Finish_space (Action.Keep_labels []))))
    in
    (* The name is this run's alone, so nobody asks for it again. *)
    Host.release_space ~config space;
    ended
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
      | Ok opened ->
        (match opened.client.browser with
         | B.Masc_browser -> Ok opened
         (* MASC's own browser left since it was seen above. A walk does not
            use the browser a person uses. *)
         | B.Ego_lite ->
           ignore (end_space opened : (Yojson.Safe.t, failure) result);
           absent))
  in
  let opening = Eio.Mutex.create () in
  let connected = ref None in
  let used = ref false in
  let connection () =
    Eio.Mutex.use_ro opening (fun () ->
      match !connected with
      | Some opened -> Ok opened
      | None ->
        Result.map
          (fun opened ->
             connected := Some opened;
             used := true;
             opened)
          (open_space ()))
  in
  (* The next look opens the space again by its name. *)
  let forget (opened : Host.opened_space) =
    match !connected with
    | Some current
      when String.equal
             (B.client_id_to_string current.client.client_id)
             (B.client_id_to_string opened.client.client_id) -> connected := None
    | Some (_ : Host.opened_space) | None -> ()
  in
  let browse url =
    Result.bind (connection ()) (fun opened ->
      let answer = open_and_read (command opened) ~sites url in
      (match answer with
       | Error (No_browser (_ : string)) -> forget opened
       | Ok (_ : landing) | Error (Not_loaded (_ : string)) -> ());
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
  (* A browser that did not get ready is no end of the walk: its answer may
     need no page. *)
  let ready () =
    let not_ready detail =
      Log.Keeper.warn "patch walk: the browser task space %S did not get ready: %s" space detail
    in
    match connection () with
    | Ok (_ : Host.opened_space) -> ()
    | Error (No_browser detail | Not_loaded detail) -> not_ready detail
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> not_ready (Printexc.to_string exn)
  in
  { ready; browse; finish }
;;

module For_testing = struct
  let page_of_data = page_of_data
end
