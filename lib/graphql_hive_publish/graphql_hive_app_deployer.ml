module P = Graphql_hive_publisher
module W = Graphql_hive_schema_publish
module D = Graphql_hive_app_deployment

type pair =
  { target : string
  ; app_version : string
  }

type bundle =
  { app_version : string
  ; documents : D.document list
  }

type status =
  | No_documents of string
  | Waiting_for_token of
      { at : float
      ; reason : string
      }
  | Skipped of pair
  | Deployed of
      { at : float
      ; app_version : string
      ; documents : int
      ; pair_write_error : string option
      }
  | Retired of
      { at : float
      ; app_version : string
      }
  | Retrying of
      { at : float
      ; reason : W.retry_reason
      ; next_in_seconds : float
      }
  | Stopped of
      { at : float
      ; reason : D.rejection W.stop_reason
      }

let status_to_string = function
  | No_documents reason -> "nothing to upload: " ^ reason
  | Waiting_for_token { reason; _ } -> "waiting for the registry token: " ^ reason
  | Skipped { target; app_version } ->
    Printf.sprintf "already active on %s (version %s)" target app_version
  | Deployed { app_version; documents; pair_write_error; _ } ->
    Printf.sprintf
      "active: version %s, %d documents%s"
      app_version
      documents
      (match pair_write_error with
       | None -> ""
       | Some error -> "; pair not saved: " ^ error)
  | Retired { app_version; _ } ->
    Printf.sprintf "version %s is retired in Hive; not activated" app_version
  | Retrying { reason; next_in_seconds; _ } ->
    Printf.sprintf
      "retrying in %.0fs after %s"
      next_in_seconds
      (W.retry_reason_to_string reason)
  | Stopped { reason; _ } ->
    "stopped until the hive_registry record changes or the server restarts: "
    ^ D.stop_reason_to_string reason
;;

let pair_file_name = "app-deployment.json"

let pair_to_json ({ target; app_version } : pair) =
  `Assoc [ "target", `String target; "app_version", `String app_version ]
;;

let pair_of_json : Yojson.Safe.t -> pair option = function
  | `Assoc fields ->
    (match List.assoc_opt "target" fields, List.assoc_opt "app_version" fields with
     | Some (`String target), Some (`String app_version) -> Some { target; app_version }
     | _, _ -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None
;;

let equal_pair (a : pair) (b : pair) =
  String.equal a.target b.target && String.equal a.app_version b.app_version
;;

type work =
  { deployment : D.deployment
  ; pair : pair
  ; documents : D.document list
  }

(* [Stopped_on stamp]: the stopped attempt used the record [stamp]; only
   another record sends again. *)
type 'stamp phase =
  | Pending of work
  | Stopped_on of 'stamp * work
  | Done

type 'stamp t =
  { pair_path : string
  ; retry_seconds : float
  ; read_token : unit -> 'stamp P.token
  ; same_stamp : 'stamp -> 'stamp -> bool
  ; post :
      headers:(string * string) list ->
      body:string ->
      (Masc_http_client.response, Masc_http_client.failure) result
  ; now : unit -> float
  ; mutable phase : 'stamp phase
  ; mutable status : status option
  }

let create
      ~pair_path
      ~target
      ~app_name
      ~retry_seconds
      ~bundle
      ~read_token
      ~same_stamp
      ~post
      ~now
  =
  let phase, status =
    match bundle with
    | Error reason -> Done, Some (No_documents reason)
    | Ok ({ app_version; documents } : bundle) ->
      let pair : pair =
        { target = Graphql_hive_settings.Target.to_string target; app_version }
      in
      (match Option.bind (Graphql_hive_pair_file.load pair_path) pair_of_json with
       | Some saved when equal_pair saved pair -> Done, Some (Skipped pair)
       | Some _ | None ->
         Pending { deployment = { D.target; app_name; app_version }; pair; documents }, None)
  in
  { pair_path
  ; retry_seconds = float_of_int retry_seconds
  ; read_token
  ; same_stamp
  ; post
  ; now
  ; phase
  ; status
  }
;;

type outcome =
  | Is_active
  | Is_retired

let rec batches = function
  | [] -> []
  | documents ->
    List.take D.max_documents_per_request documents
    :: batches (List.drop D.max_documents_per_request documents)
;;

let deploy t ~token { deployment; documents; pair = _ } =
  let open Result.Syntax in
  let retry_seconds = t.retry_seconds in
  let post body = t.post ~headers:(W.request_headers ~token) ~body in
  let* state = D.read_created ~retry_seconds (post (D.create_body deployment)) in
  match state with
  | D.Active -> Ok Is_active
  | D.Retired -> Ok Is_retired
  | D.Pending ->
    let* () =
      List.fold_left
        (fun sent documents ->
           let* () = sent in
           D.read_added
             ~retry_seconds
             ~documents
             (post (D.add_documents_body deployment documents)))
        (Ok ())
        (batches documents)
    in
    let* () = D.read_activated ~retry_seconds (post (D.activate_body deployment)) in
    Ok Is_active
;;

let attempt t ~token ~stamp work =
  let answer = deploy t ~token work in
  let at = t.now () in
  let app_version = work.pair.app_version in
  match answer with
  | Ok Is_active ->
    let pair_write_error =
      match Graphql_hive_pair_file.save t.pair_path (pair_to_json work.pair) with
      | Ok () -> None
      | Error reason -> Some reason
    in
    t.phase <- Done;
    t.status
    <- Some
         (Deployed
            { at; app_version; documents = List.length work.documents; pair_write_error });
    P.Finished
  | Ok Is_retired ->
    t.phase <- Done;
    t.status <- Some (Retired { at; app_version });
    P.Finished
  | Error (W.Retry_later { seconds; reason }) ->
    t.phase <- Pending work;
    t.status <- Some (Retrying { at; reason; next_in_seconds = seconds });
    P.Wait seconds
  | Error (W.Stopped_by reason) ->
    t.phase <- Stopped_on (stamp, work);
    t.status <- Some (Stopped { at; reason });
    P.Wait t.retry_seconds
;;

let tick t =
  match t.phase with
  | Done -> P.Finished
  | Pending work ->
    (match t.read_token () with
     | P.Token { value; stamp } -> attempt t ~token:value ~stamp work
     | P.No_token reason ->
       (* [at] is when the wait began; the same reason keeps it. *)
       (match t.status with
        | Some (Waiting_for_token { reason = held; _ }) when String.equal held reason -> ()
        | Some
            ( No_documents _ | Waiting_for_token _ | Skipped _ | Deployed _ | Retired _
            | Retrying _ | Stopped _ )
        | None -> t.status <- Some (Waiting_for_token { at = t.now (); reason }));
       P.Wait t.retry_seconds)
  | Stopped_on (held, work) ->
    (match t.read_token () with
     | P.Token { value; stamp } when not (t.same_stamp held stamp) ->
       attempt t ~token:value ~stamp work
     | P.Token _ -> P.Wait t.retry_seconds
     | P.No_token reason ->
       (* As in the publisher: a record that no longer reads is the news. *)
       t.phase <- Pending work;
       t.status <- Some (Waiting_for_token { at = t.now (); reason });
       P.Wait t.retry_seconds)
;;

let status t = t.status

let run ~sleep ~on_status t =
  P.drive ~sleep ~on_status ~status:(fun () -> status t) ~tick:(fun () -> tick t)
;;

let installed : (unit -> status option) Atomic.t = Atomic.make (fun () -> None)
let install read = Atomic.set installed read
let current () = (Atomic.get installed) ()
