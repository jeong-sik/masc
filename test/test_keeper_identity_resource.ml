(* keeper_identity_resource: the documents an attached work service publishes
    beside its tools, read by the Keeper that attached it (RFC
    a-keeper-uses-any-mcp-server-through-masc, L5b).

    Three claims, each against real files under a temp base path and a
    recorded service:

    1. a document reaches the model the way a tool answer does: inline when
       it fits, its beginning and a marker when it does not, a blob kept as a
       byte artifact, and text the service addressed to the assistant alone
       kept out of what a person reads;
    2. a read is admitted when it is called: the service has to be one whose
       tools this Keeper's turn offers, and nothing reaches a service that is
       not;
    3. a failure of a read never speaks of an effect, and a credential the
       service refuses after the read was sent is renewed once and the read
       sent again. *)

module Account = Keeper_oauth_account
module Declarations = Keeper_oauth_declarations
module Execution = Masc.Keeper_tool_execution
module Identity_tools = Masc.Keeper_identity_tools
module Offer = Mcp_client_offer
module Pending = Keeper_oauth_pending
module Projection = Masc.Keeper_secret_projection
module Provider = Keeper_oauth_provider
module Resource = Masc.Keeper_identity_resource
module Store = Keeper_oauth_client_store
module Switch = Masc.Keeper_identity_switch

let check = Alcotest.check
let keeper = "resource-fixture"

(* Far above any document here, so a case that stores one names its own
   ceiling. *)
let inline_ceiling_bytes = 65_536

let account_or_fail name =
  match Account.of_string name with
  | Ok account -> account
  | Error problem -> Alcotest.failf "%S is not an account name: %s" name problem
;;

let https url =
  match Https_address.of_string url with
  | Some address -> address
  | None -> Alcotest.failf "%s is not an https address" url
;;

let with_base_path f =
  let base_path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "masc-identity-resource-%d-%d" (Unix.getpid ()) (Random.int 1_000_000))
  in
  Unix.mkdir base_path 0o700;
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      Eio_main.run
      @@ fun env ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      f base_path)
;;

let provider_or_fail id =
  match Declarations.find id with
  | Some (Declarations.Declared provider) -> provider
  | Some (Declarations.Unreadable { problem; _ }) ->
    Alcotest.failf "the %s declaration does not read: %s" id problem
  | None -> Alcotest.failf "no provider is declared as %s" id
;;

let rec mkdir_p dir =
  if not (Sys.file_exists dir) then (mkdir_p (Filename.dirname dir); Unix.mkdir dir 0o700)
;;

let write_file path content =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

let tool name =
  { Mcp_client.name
  ; output = Mcp_output_contract.empty
  ; description = "does " ^ name
  ; input_schema = `Assoc [ ("type", `String "object") ]
  ; read_only = Some true
  }
;;

(* The catalog is written by an attach or a refresh against a live service.
   Writing it here is what lets the rest run without one. *)
let save_catalog ?(tools = []) ~base_path ~provider ~account () =
  let attachment =
    Pending.capture_attachment (Pending.for_base_path base_path) ~keeper:keeper
      ~provider_id:provider.Provider.id ~account
  in
  match Pending.begin_catalog attachment with
  | None -> Alcotest.fail "the catalog publication was superseded"
  | Some publication ->
    (match
       Identity_tools.save ~publication
         { Identity_tools.provider_id = provider.Provider.id
         ; provider_label = provider.Provider.label
         ; discovered_at = 0.
         ; tools
         }
     with
     | Pending.Published () -> ()
     | Pending.Publication_superseded -> Alcotest.fail "the catalog was superseded"
     | Pending.Publication_failed problem -> Alcotest.failf "saving failed: %s" problem)
;;

(* The Keeper's file, where the profile's selection of attached tools lives.
   None names no selection and keeps every offered tool. *)
let seed_keeper_toml ~base_path ?attached_allow () =
  let path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper in
  let selection =
    match attached_allow with
    | None -> ""
    | Some names ->
      Printf.sprintf "\n[keeper.tools]\nattached_allow = [%s]\n"
        (String.concat ", " (List.map (fun name -> Printf.sprintf "%S" name) names))
  in
  write_file path
    (Printf.sprintf
       "[keeper]\n\
        activation_mode = \"manual\"\n\
        sandbox_profile = \"docker\"\n\
        sandbox_image = \"base\"\n\
        instructions = \"Test keeper.\"%s"
       selection)
;;

(* A Keeper attached to atlassian in one account, whose access token is
   projected and has no expiry masc can read: nothing renews it before a
   call. Its file names no selection of attached tools, so the turn keeps
   every tool the service offered. *)
let attached ~base_path ?(tools = [ tool "getJiraIssue" ]) ?account () =
  let provider = provider_or_fail "atlassian" in
  let account = Option.value account ~default:Account.default in
  save_catalog ~base_path ~provider ~tools ~account ();
  seed_keeper_toml ~base_path ();
  provider, account
;;

let project_token ~base_path ~provider ~account value =
  let name = (Provider.places provider ~account).Provider.token_env in
  match
    Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
      ~name ~value
  with
  | Ok () -> ()
  | Error message -> Alcotest.failf "could not project a token: %s" message
;;

let never_token_post ~url:_ ~headers:_ ~body:_ =
  Alcotest.fail "the token endpoint was reached when it should not have been"
;;

let never_discover ~mcp_url:_ =
  Alcotest.fail "renewal reached the network when it should not have been"
;;

let never_endpoint_post _ =
  Alcotest.fail "a host-token call reached a Remote_ssh endpoint"
;;

(* One text document as a service returns it from resources/read. *)
let document uri text =
  `Assoc
    [ "contents"
    , `List
        [ `Assoc
            [ "uri", `String uri; "mimeType", `String "text/markdown"; "text", `String text ] ] ]
;;

(* What the recorded service answers, by request. [refuses] names the requests
   it answers 401: the handshake takes any token there, so a refusal reaches
   the read after it was sent. *)
type service =
  { capabilities : Yojson.Safe.t;
    contents : Yojson.Safe.t;
    resources : Yojson.Safe.t;
    read_error : string option;
    refuses : (string * string) list -> string -> bool;
  }

(* A service that publishes resources: one guide document and two listed
   addresses. *)
let publishing_service ?read_error ?contents ?refuses () =
  { capabilities = `Assoc [ "resources", `Assoc [] ]
  ; contents = Option.value contents ~default:(document "skill://x/guide" "the guide")
  ; resources =
      `Assoc
        [ "resources"
        , `List
            [ `Assoc [ "uri", `String "skill://x/guide"; "name", `String "guide" ]
            ; `Assoc
                [ "uri", `String "skill://x/rules"; "name", `String "rules"
                ; "description", `String "How to work here" ]
            ] ]
  ; read_error
  ; refuses = Option.value refuses ~default:(fun _headers _method -> false)
  }
;;

(* The service on the wire, recorded. Nothing here reaches a network. *)
let recording service () =
  let sent = ref [] in
  let post ~url:_ ~headers ~body =
    sent := (headers, body) :: !sent;
    let request = Yojson.Safe.from_string body in
    let method_ =
      match Yojson.Safe.Util.member "method" request with
      | `String method_ -> Some method_
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None
    in
    let id = Yojson.Safe.Util.member "id" request in
    let with_id fields = Yojson.Safe.to_string (`Assoc ([ "jsonrpc", `String "2.0"; "id", id ] @ fields)) in
    let answer result =
      Ok
        { Masc_http_client.status = 200
        ; headers = [ ("content-type", "application/json") ]
        ; body = with_id [ "result", result ]
        }
    in
    if (match method_ with Some method_ -> service.refuses headers method_ | None -> false)
    then
      Ok
        { Masc_http_client.status = 401
        ; headers = [ ("content-type", "application/json") ]
        ; body = {|{"error":"invalid_token"}|}
        }
    else
      match method_ with
      | Some "server/discover" ->
        (* An older server: the probe is not known, and the handshake follows. *)
        Ok
          { Masc_http_client.status = 200
          ; headers = [ ("content-type", "application/json") ]
          ; body =
              with_id
                [ "error", `Assoc [ "code", `Int (-32601); "message", `String "not found" ] ]
          }
      | Some "initialize" ->
        answer
          (`Assoc
             [ "protocolVersion", `String Mcp_transport_protocol.default_protocol_version
             ; "capabilities", service.capabilities
             ])
      | Some "resources/read" ->
        (match service.read_error with
         | Some message ->
           Ok
             { Masc_http_client.status = 200
             ; headers = [ ("content-type", "application/json") ]
             ; body =
                 with_id
                   [ "error", `Assoc [ "code", `Int (-32602); "message", `String message ] ]
             }
         | None -> answer service.contents)
      | Some "resources/list" -> answer service.resources
      | Some _ | None -> answer (`Assoc [])
  in
  let mcp_post : Mcp_client.post = { deadline_s = 60.; send = (fun ~deadline:_ -> post) } in
  ( { Identity_tools.mcp_post
    ; token_post = never_token_post
    ; discover = never_discover
    ; endpoint_post = never_endpoint_post
    }
  , sent )
;;

(* The requests the service was sent, oldest first. *)
let requests sent =
  List.filter_map
    (fun (_, body) ->
       match Yojson.Safe.Util.member "method" (Yojson.Safe.from_string body) with
       | `String method_ -> Some method_
       | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None)
    (List.rev !sent)
;;

let count sent method_ = List.length (List.filter (String.equal method_) (requests sent))
;;

let handle ~base_path ?transports args =
  Resource.handle ~config:(Masc.Workspace.default_config base_path) ~keeper_name:keeper
    ?transports ~inline_ceiling_bytes:(fun () -> inline_ceiling_bytes) ~args ()
;;

let read uri =
  `Assoc [ ("provider", `String "atlassian"); ("action", `String "read"); ("uri", `String uri) ]
;;

let listing = `Assoc [ ("provider", `String "atlassian"); ("action", `String "list") ]
;;

let text_of = function
  | Agent_core.Types.Text text -> text
  | _ -> Alcotest.fail "a block that is not text"
;;

let blocks_of execution =
  match execution.Execution.content_blocks with
  | Some blocks -> List.map text_of blocks
  | None -> Alcotest.fail "the execution carried no blocks for the model"
;;

let contains ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  n = 0 || scan 0
;;

(* Where [needle] starts in [haystack], or fail: only used where it is known
   to be there. *)
let position ~needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec scan i =
    if i + n > h then Alcotest.failf "%S is not in the text" needle
    else if String.sub haystack i n = needle then i
    else scan (i + 1)
  in
  scan 0
;;

(* A call that did not answer, with the class it was recorded under. Every
   failure of a read proves no effect. Its words are what each case checks. *)
let failed_with ~class_ execution =
  ( match execution.Execution.disposition with
    | Tool_result.Failed recorded when recorded = class_ -> ()
    | Tool_result.Failed other ->
        Alcotest.failf "it failed with another class: %s: %s"
          (Tool_result.tool_failure_class_to_string other) execution.Execution.raw_output
    | Tool_result.Completed () | Tool_result.Deferred () -> Alcotest.fail "the call was not refused" );
  check (Alcotest.bool) "a failure of a read proves no effect" true
    (execution.Execution.failure_effect_disposition = Tool_result.Proven_pre_effect);
  execution.Execution.raw_output
;;

(* masc refused it, and nothing of the read reached the service. *)
let refused execution = failed_with ~class_:Tool_result.Policy_rejection execution

(* The service or the way to it failed, or the document came back and could
   not be kept. As a tool call's failure, this is a runtime failure. *)
let failed_on_the_way execution = failed_with ~class_:Tool_result.Runtime_failure execution

let completed execution =
  ( match execution.Execution.disposition with
    | Tool_result.Completed () -> ()
    | Tool_result.Failed class_ ->
        Alcotest.failf "the read failed (%s): %s"
          (Tool_result.tool_failure_class_to_string class_) execution.Execution.raw_output
    | Tool_result.Deferred () -> Alcotest.fail "a read was deferred" );
  execution
;;

(* ---- the document ---- *)

let project ~base_path ~ceiling answer =
  let retained = ref [] in
  let projection =
    Identity_tools.tool_result_of_read ~base_path ~inline_ceiling_bytes:ceiling
      ~retain_artifacts:(fun roots -> retained := roots) answer
  in
  let output =
    match projection.Identity_tools.tool_result with
    | Ok output -> output
    | Error error -> Alcotest.fail error.Agent_core.Types.message
  in
  let blocks =
    match output.Agent_core.Types.content_blocks with
    | Some blocks -> List.map text_of blocks
    | None -> Alcotest.fail "the model was given no blocks"
  in
  output, blocks, !retained
;;

let fetch ~base_path sha256 =
  match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
  | Ok (Some bytes) -> bytes
  | Ok None -> Alcotest.fail "nothing is stored at that address"
  | Error error -> Alcotest.fail (Tool_blob_store.fetch_error_to_string error)
;;

let test_a_text_document_reaches_the_model_inline () =
  with_base_path
  @@ fun base_path ->
  let answer =
    Identity_tools.read_answer_of_contents
      [ Offer.Text { uri = "skill://x/guide"; mime_type = Some "text/markdown"; text = "# Guide\nRead me."; annotations = None } ]
  in
  check (Alcotest.bool) "the adapter makes an answer, not an error" false answer.Mcp_client.is_error;
  let output, blocks, retained = project ~base_path ~ceiling:inline_ceiling_bytes (Ok answer) in
  (match blocks with
   | [ reference; text ] ->
       check (Alcotest.bool) "the first block is the reference to the address" true
         (String.starts_with ~prefix:"MCP resource reference: " reference
          && contains ~needle:"skill://x/guide" reference);
       check Alcotest.string "the second is the document itself" "# Guide\nRead me." text
   | _ -> Alcotest.fail "the model was not given a reference and the document");
  check (Alcotest.bool) "the inline text carries the document" true
    (contains ~needle:"# Guide\nRead me." output.Agent_core.Types.content);
  check (Alcotest.int) "only the received answer was kept" 1 (List.length retained);
  check (Alcotest.bool) "and it is the private receipt, which no view shows" true
    (List.for_all
       (fun (reference : Tool_output.artifact_ref) ->
          String.equal reference.mime Masc.Keeper_mcp_content.private_result_mime)
       retained)
;;

let test_a_blob_document_is_kept_as_a_byte_artifact () =
  with_base_path
  @@ fun base_path ->
  let answer =
    Identity_tools.read_answer_of_contents
      [ Offer.Blob
          { uri = "skill://x/data.bin"; mime_type = Some "application/octet-stream"; base64 = "YmluYXJ5"; annotations = None } ]
  in
  check (Alcotest.bool) "the adapter makes an answer, not an error" false answer.Mcp_client.is_error;
  let _output, blocks, _ = project ~base_path ~ceiling:inline_ceiling_bytes (Ok answer) in
  (* Three blocks, as a tool answer that brings media leaves them: the
     address, the artifact under it, and the manifest of what was kept. *)
  let sha256 =
    match blocks with
    | [ reference; kept; manifest ] ->
        check (Alcotest.bool) "the first block is the reference to the address" true
          (String.starts_with ~prefix:"MCP resource reference: " reference);
        check (Alcotest.bool) "the second names the blob's address and media type" true
          (String.starts_with ~prefix:"MCP resource skill://x/data.bin (application/octet-stream):" kept);
        check (Alcotest.bool) "and carries a marker" true (contains ~needle:"[masc:blob sha256=" kept);
        check (Alcotest.bool) "the third is the manifest of the artifact" true
          (String.starts_with ~prefix:"[masc:blob sha256=" manifest);
        String.sub kept (position ~needle:"sha256=" kept + 7) 64
    | _ -> Alcotest.fail "the model was not given a reference, an artifact and the manifest"
  in
  (* The marker's hash is the address of the bytes in the workspace blob
     store: the model reads them by it, and so does this case. *)
  check Alcotest.string "the bytes are kept under that address" "binary"
    (fetch ~base_path (Result.get_ok (Agent_core_sha256.of_hex sha256)))
;;

let long_document =
  String.concat "\n" (List.init 2_000 (fun line -> Printf.sprintf "%04d 페이지 본문 한 줄" line))
;;

let test_a_long_document_gives_its_beginning_and_a_marker () =
  with_base_path
  @@ fun base_path ->
  let answer =
    Identity_tools.read_answer_of_contents
      [ Offer.Text { uri = "skill://x/guide"; mime_type = None; text = long_document; annotations = None } ]
  in
  let output, blocks, _ = project ~base_path ~ceiling:256 (Ok answer) in
  let marker = output.Agent_core.Types.content in
  let sha256 =
    match Tool_output.decode_from_agent_core marker with
    | Tool_output.Decoded reference -> reference.Tool_output.sha256
    | Tool_output.Not_marker | Tool_output.Invalid_marker _ ->
        Alcotest.failf "the model was given no marker: %S" (String.sub marker 0 80)
  in
  (* The stored text is the reference to the address, then the document. *)
  let stored = fetch ~base_path sha256 in
  check (Alcotest.bool) "the stored text holds the whole document" true
    (contains ~needle:long_document stored);
  (match blocks with
   | [ beginning; stored_marker ] ->
       check Alcotest.string "the marker is the second block" marker stored_marker;
       check (Alcotest.bool) "the first block is the beginning of the stored text" true
         (String.starts_with ~prefix:beginning stored);
       check (Alcotest.bool) "and carries the document's first line" true
         (contains ~needle:"0000 페이지 본문 한 줄" beginning);
       check (Alcotest.bool) "no more than 4,096 bytes of it" true (String.length beginning <= 4096);
       check (Alcotest.bool) "and shorter than the whole" true
         (String.length beginning < String.length stored)
   | _ -> Alcotest.fail "the model was not given a beginning and a marker")
;;

(* ---- admission ---- *)

let test_the_arguments_are_read_strictly () =
  with_base_path
  @@ fun base_path ->
  seed_keeper_toml ~base_path ();
  let transports, sent = recording (publishing_service ()) () in
  let refused args = refused (handle ~base_path ~transports args) in
  check (Alcotest.bool) "an unknown argument" true
    (contains ~needle:"takes no depth argument"
       (refused (`Assoc [ ("provider", `String "atlassian"); ("action", `String "read"); ("uri", `String "skill://x"); ("depth", `Int 2) ])));
  check (Alcotest.bool) "an argument given twice" true
    (contains ~needle:"takes each argument once"
       (refused (`Assoc [ ("provider", `String "atlassian"); ("provider", `String "figma"); ("action", `String "list") ])));
  check (Alcotest.bool) "a read with no address" true
    (contains ~needle:"uri is required with action read"
       (refused (`Assoc [ ("provider", `String "atlassian"); ("action", `String "read") ])));
  check (Alcotest.bool) "a blank address" true
    (contains ~needle:"uri must not be blank" (refused (read "")));
  check (Alcotest.bool) "a list with an address" true
    (contains ~needle:"takes no address"
       (refused (`Assoc [ ("provider", `String "atlassian"); ("action", `String "list"); ("uri", `String "skill://x") ])));
  check (Alcotest.bool) "a service that is not named" true
    (contains ~needle:"provider is required" (refused (`Assoc [ ("action", `String "list") ])));
  check (Alcotest.bool) "arguments that are not an object" true
    (contains ~needle:"takes an object" (refused (`List [ `String "atlassian" ])));
  check (Alcotest.int) "nothing was sent for any of them" 0 (List.length !sent)
;;

let test_a_service_this_keeper_is_not_attached_to_is_refused_before_any_session () =
  with_base_path
  @@ fun base_path ->
  seed_keeper_toml ~base_path ();
  let transports, sent = recording (publishing_service ()) () in
  (* figmadesktop asks for no credential: nothing but an attachment stands
     between a call and its server. *)
  let message =
    refused
      (handle ~base_path ~transports
         (`Assoc
            [ ("provider", `String "figmadesktop"); ("action", `String "read")
            ; ("uri", `String "skill://index.json") ]))
  in
  check (Alcotest.bool) "says the Keeper is not attached" true
    (contains ~needle:"This Keeper is not attached to figmadesktop" message);
  check (Alcotest.bool) "and names what can be read" true
    (contains ~needle:"This Keeper can read no attached service right now" message);
  check (Alcotest.int) "no session was opened" 0 (List.length !sent)
;;

let test_an_undeclared_service_is_refused () =
  with_base_path
  @@ fun base_path ->
  let transports, sent = recording (publishing_service ()) () in
  let message =
    refused
      (handle ~base_path ~transports
         (`Assoc [ ("provider", `String "nope"); ("action", `String "read"); ("uri", `String "skill://x") ]))
  in
  check (Alcotest.bool) "says no service has that name" true
    (contains ~needle:"No service is declared as \"nope\"" message);
  check (Alcotest.int) "no session was opened" 0 (List.length !sent)
;;

let test_a_switched_off_service_is_not_read () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let config = Masc.Workspace.default_config base_path in
  (match Switch.set config ~actor:"resource-test" ~keeper_name:keeper ~provider_id:provider.Provider.id ~enabled:false with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not switch the service off: %s" message);
  let transports, sent = recording (publishing_service ()) () in
  let message = refused (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.bool) "says an operator switched it off" true
    (contains ~needle:"An operator switched atlassian off for this Keeper" message);
  check (Alcotest.int) "no session was opened" 0 (List.length !sent)
;;

let test_a_service_whose_tools_the_profile_keeps_none_of_is_not_read () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  seed_keeper_toml ~base_path ~attached_allow:[] ();
  let transports, sent = recording (publishing_service ()) () in
  let message = refused (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.bool) "says the profile keeps none of its tools" true
    (contains ~needle:"keeps none of its tools" message);
  check (Alcotest.int) "no session was opened" 0 (List.length !sent)
;;

(* ---- the session ---- *)

let test_a_read_reaches_the_service_and_answers_with_the_document () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let transports, sent = recording (publishing_service ()) () in
  let execution = completed (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.list Alcotest.string) "the handshake, then one read"
    [ "server/discover"; "initialize"; "notifications/initialized"; "resources/read" ]
    (requests sent);
  check (Alcotest.bool) "what a person reads is the document" true
    (contains ~needle:"the guide" execution.Execution.raw_output);
  check (Alcotest.list Alcotest.string) "and so is what the model reads"
    [ "MCP resource reference: {\"uri\":\"skill://x/guide\",\"mimeType\":\"text/markdown\"}"; "the guide" ]
    (blocks_of execution)
;;

let test_a_listing_names_every_address () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let transports, sent = recording (publishing_service ()) () in
  let execution = completed (handle ~base_path ~transports listing) in
  check (Alcotest.int) "one list request" 1 (count sent "resources/list");
  let listing = Yojson.Safe.from_string (List.hd (blocks_of execution)) in
  (* One text block holding the rows as a JSON list: an address is copied
     exactly, and nothing is wrapped around the list. *)
  let rows =
    match listing with
    | `List rows -> rows
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ ->
        Alcotest.fail "the listing is not a list"
  in
  let uris =
    List.map
      (fun row ->
         match Yojson.Safe.Util.member "uri" row with
         | `String uri -> uri
         | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ ->
           Alcotest.fail "a listed resource has no address")
      rows
  in
  check (Alcotest.list Alcotest.string) "every address, as the service lists them"
    [ "skill://x/guide"; "skill://x/rules" ] uris;
  check (Alcotest.bool) "and each row keeps what the service said of it" true
    (contains ~needle:"How to work here" execution.Execution.raw_output)
;;

let test_a_server_that_publishes_no_resources_is_refused_before_the_request () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let transports, sent = recording { (publishing_service ()) with capabilities = `Assoc [] } () in
  let message = refused (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.int) "the session opened" 1 (count sent "initialize");
  check (Alcotest.int) "and no read was sent" 0 (count sent "resources/read");
  check (Alcotest.bool) "says the service publishes no resources" true
    (contains ~needle:"publishes no resources" message)
;;

let test_a_read_names_its_account_when_the_keeper_holds_several () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  let work = account_or_fail "work" in
  save_catalog ~base_path ~provider ~tools:[ tool "getJiraIssue" ] ~account:work ();
  project_token ~base_path ~provider ~account "the-default-token";
  project_token ~base_path ~provider ~account:work "the-work-token";
  (* Only the work account's token is accepted, so a read that reached the
     service as another account would be refused there. *)
  let refuses headers _method = List.assoc_opt "Authorization" headers <> Some "Bearer the-work-token" in
  let transports, sent = recording (publishing_service ~refuses ()) () in
  let message = refused (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.bool) "a call that names no account is refused" true
    (contains ~needle:"account is required; name one of: default, work" message);
  check (Alcotest.int) "and opens no session" 0 (List.length !sent);
  let as_work = `Assoc [ ("provider", `String "atlassian"); ("action", `String "read"); ("uri", `String "skill://x/guide"); ("account", `String "work") ] in
  let execution = completed (handle ~base_path ~transports as_work) in
  check (Alcotest.int) "the read went as the named account" 1 (count sent "resources/read");
  check (Alcotest.bool) "and answered" true (contains ~needle:"the guide" execution.Execution.raw_output);
  let message = refused (handle ~base_path ~transports (`Assoc [ ("provider", `String "atlassian"); ("action", `String "read"); ("uri", `String "skill://x/guide"); ("account", `String "home") ])) in
  check (Alcotest.bool) "an account this Keeper does not hold is refused" true
    (contains ~needle:"\"home\" is not one this tool can use" message)
;;

let test_text_addressed_to_the_assistant_alone_stays_out_of_what_a_person_reads () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let contents =
    `Assoc
      [ "contents"
      , `List
          [ `Assoc
              [ "uri", `String "skill://x/private"; "text", `String "assistant-only-words"
              ; "annotations", `Assoc [ "audience", `List [ `String "assistant" ] ] ] ] ]
  in
  let transports, _ = recording (publishing_service ~contents ()) () in
  let execution = completed (handle ~base_path ~transports (read "skill://x/private")) in
  check (Alcotest.bool) "the model reads it" true
    (List.exists (contains ~needle:"assistant-only-words") (blocks_of execution));
  check (Alcotest.bool) "a person does not" false
    (contains ~needle:"assistant-only-words" execution.Execution.raw_output);
  check (Alcotest.bool) "the judge of a later call reads what the model reads" true
    (Option.exists (contains ~needle:"assistant-only-words") execution.Execution.whole_text)
;;

(* ---- failures and renewal ---- *)

(* The model's error for a read that failed. Nothing is kept on this path. *)
let failure_of ~base_path read_error =
  let projection =
    Identity_tools.tool_result_of_read ~base_path ~inline_ceiling_bytes:inline_ceiling_bytes
      ~retain_artifacts:(fun _roots -> ()) (Error read_error)
  in
  match projection.Identity_tools.tool_result with
  | Error error -> error
  | Ok _ -> Alcotest.fail "a failed read reached the model as an answer"
;;

(* A status from the service says whether the same read can answer later. A
   rate limit and a server error can. A missing document cannot, and the
   model is not told to send the read again. *)
let test_a_status_from_the_service_says_whether_the_same_read_can_answer () =
  with_base_path
  @@ fun base_path ->
  let with_status status =
    let error =
      Mcp_client.Http
        { status
        ; body = Mcp_client.Server_text.of_string {|{"error":"nothing there"}|}
        ; www_authenticate = []
        ; bearer_error = None
        ; required_scope = None
        ; resource_metadata = None
        }
    in
    failure_of ~base_path (Identity_tools.Read_failed { error; credential = Identity_tools.This_host })
  in
  check (Alcotest.bool) "a missing document does not answer later" false
    (with_status 404).Agent_core.Types.recoverable;
  check (Alcotest.bool) "a rate limit may" true (with_status 429).Agent_core.Types.recoverable;
  check (Alcotest.bool) "a server error may" true (with_status 503).Agent_core.Types.recoverable;
  check (Alcotest.bool) "a missing document is a deterministic failure" true
    ((with_status 404).Agent_core.Types.error_class = Some Agent_core.Types.Deterministic);
  check (Alcotest.bool) "and a server error is a transient one" true
    ((with_status 503).Agent_core.Types.error_class = Some Agent_core.Types.Transient)
;;

let test_a_failed_read_never_speaks_of_an_effect () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "the-keepers-token";
  let transports, _ = recording (publishing_service ~read_error:"Unknown resource URI" ()) () in
  let message = failed_on_the_way (handle ~base_path ~transports (read "skill://x/missing")) in
  check (Alcotest.bool) "the service's words reach the model" true
    (contains ~needle:"Unknown resource URI" message);
  check (Alcotest.bool) "and say nothing about an effect or a state to check" false
    (contains ~needle:"check its state" message);
  (* A document that came back and could not be read is described the same
     way: its blob is not base64, so nothing of it can be kept. *)
  let broken =
    `Assoc
      [ "contents"
      , `List [ `Assoc [ "uri", `String "skill://x/broken"; "blob", `String "not base64" ] ] ]
  in
  let transports, _ = recording (publishing_service ~contents:broken ()) () in
  let message = failed_on_the_way (handle ~base_path ~transports (read "skill://x/broken")) in
  check (Alcotest.bool) "it says the document could not be kept" true
    (contains ~needle:"could not be kept or read" message);
  check (Alcotest.bool) "and says nothing of an effect or a state to check" false
    (contains ~needle:"check its state" message || contains ~needle:"effect is unknown" message)
;;

(* The token is already inside the renewal window when the read is called, so
   it is renewed first. The service then refuses that one too: the second
   renewal has to start from the credential the first one published. Started
   from the one captured before it, it is refused as superseded and the model
   is told to attach again while a refresh token sits unused. *)
let test_a_refusal_after_a_proactive_renewal_is_cleared_by_one_more () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "stale-token";
  (match
     Projection.set_env_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
       ~name:(Provider.places provider ~account).Provider.expiry_env ~value:"100"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store an expiry: %s" message);
  (match
     Projection.set_file_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  (match
     Store.save_binding
       ~path:
         (Identity_tools.client_binding_path ~base_path ~keeper_name:keeper
            ~provider_id:provider.Provider.id ~account)
       (Store.Bound_to_registered
          { Store.Registered.client_id = "client-abc"; client_secret = None; secret_expires_at = None })
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not record the login's client: %s" message);
  (* The handshake takes any token; a read is answered only with the second
     renewed one, so the proactive one is refused after it was sent. *)
  let refuses headers method_ =
    String.equal method_ "resources/read"
    && List.assoc_opt "Authorization" headers <> Some "Bearer the-second-one"
  in
  let transports, sent = recording (publishing_service ~refuses ()) () in
  let renewals = ref 0 in
  let token_post ~url:_ ~headers:_ ~body:_ =
    incr renewals;
    let access_token = if !renewals = 1 then "the-first-one" else "the-second-one" in
    Ok
      (200,
       Printf.sprintf {|{"access_token":%S,"refresh_token":"rotated","expires_in":28800}|} access_token)
  in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  let transports = { transports with Identity_tools.token_post; discover } in
  let execution = completed (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.int) "two renewals: one before the read, one after the refusal" 2 !renewals;
  check (Alcotest.int) "the read was sent twice: once refused, once answered" 2
    (count sent "resources/read");
  check (Alcotest.bool) "the answer is the document" true
    (contains ~needle:"the guide" execution.Execution.raw_output)
;;

(* The accounts a read may name are the ones whose catalog reads, as they are
   for a tool call. One of two accounts has a catalog that does not read: a
   read that names it is refused, and with one account left no name is
   needed. *)
let test_an_account_whose_catalog_does_not_read_is_not_read () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  let work = account_or_fail "work" in
  save_catalog ~base_path ~provider ~tools:[ tool "getJiraIssue" ] ~account:work ();
  write_file
    (Identity_tools.catalog_path ~base_path ~keeper_name:keeper
       ~provider_id:provider.Provider.id ~account:work)
    "{ this is not json";
  project_token ~base_path ~provider ~account "the-default-token";
  let transports, sent = recording (publishing_service ()) () in
  let as_work =
    `Assoc
      [ ("provider", `String "atlassian"); ("action", `String "read")
      ; ("uri", `String "skill://x/guide"); ("account", `String "work") ]
  in
  let message = refused (handle ~base_path ~transports as_work) in
  check (Alcotest.bool) "a read that names it is refused" true
    (contains ~needle:"\"work\" is not one this tool can use; name one of: default" message);
  check (Alcotest.int) "and opens no session" 0 (List.length !sent);
  let execution = completed (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.bool) "with one account left, a read needs no name" true
    (contains ~needle:"the guide" execution.Execution.raw_output)
;;

(* The service refuses the credential after the read was sent: nothing was
   changed, so the token is renewed once and the read sent again. A tool
   call is not sent again there, because its outcome may be unknown. *)
let test_a_refused_credential_after_the_read_is_renewed_once_and_the_read_sent_again () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "stale-token";
  (match
     Projection.set_file_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  (match
     Store.save_binding
       ~path:
         (Identity_tools.client_binding_path ~base_path ~keeper_name:keeper
            ~provider_id:provider.Provider.id ~account)
       (Store.Bound_to_registered
          { Store.Registered.client_id = "client-abc"; client_secret = None; secret_expires_at = None })
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not record the login's client: %s" message);
  (* The handshake accepts any token and the read only the renewed one, so
     the 401 comes back after the read was sent. *)
  let refuses headers method_ =
    String.equal method_ "resources/read"
    && List.assoc_opt "Authorization" headers <> Some "Bearer the-new-one"
  in
  let transports, sent = recording (publishing_service ~refuses ()) () in
  let renewals = ref 0 in
  let token_post ~url:_ ~headers:_ ~body:_ =
    incr renewals;
    Ok (200, {|{"access_token":"the-new-one","refresh_token":"rotated","expires_in":28800}|})
  in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  let transports = { transports with Identity_tools.token_post; discover } in
  let execution = completed (handle ~base_path ~transports (read "skill://x/guide")) in
  check (Alcotest.int) "one renewal" 1 !renewals;
  check (Alcotest.int) "the read was sent twice: once refused, once answered" 2 (count sent "resources/read");
  check (Alcotest.bool) "the answer is the document" true
    (contains ~needle:"the guide" execution.Execution.raw_output)
;;

(* Two reads overlap and both present the refused token. The one refused last
   takes the token its sibling stored instead of failing. *)
let test_a_refusal_that_arrives_after_a_sibling_renewed_uses_the_siblings_token () =
  with_base_path
  @@ fun base_path ->
  let provider, account = attached ~base_path () in
  project_token ~base_path ~provider ~account "stale-token";
  (match
     Projection.set_file_entry ~base_path ~keeper_name:keeper ~scope:Projection.Keeper_secret
       ~container_path:provider.Provider.refresh_token_file ~value:"the-refresh-token"
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not store a refresh token: %s" message);
  (match
     Store.save_binding
       ~path:
         (Identity_tools.client_binding_path ~base_path ~keeper_name:keeper
            ~provider_id:provider.Provider.id ~account)
       (Store.Bound_to_registered
          { Store.Registered.client_id = "client-abc"; client_secret = None; secret_expires_at = None })
   with
   | Ok () -> ()
   | Error message -> Alcotest.failf "could not record the login's client: %s" message);
  (* While the first read waits for its 401, a second read is refused, renews
     the token and finishes. *)
  let sibling = ref None in
  let refuses headers method_ =
    let refused =
      String.equal method_ "resources/read"
      && List.assoc_opt "Authorization" headers <> Some "Bearer the-new-one"
    in
    (match !sibling with
     | Some run when refused ->
       sibling := None;
       run ()
     | Some _ | None -> ());
    refused
  in
  let transports, sent = recording (publishing_service ~refuses ()) () in
  let renewals = ref 0 in
  let token_post ~url:_ ~headers:_ ~body:_ =
    incr renewals;
    Ok (200, {|{"access_token":"the-new-one","refresh_token":"rotated","expires_in":28800}|})
  in
  let discover ~mcp_url:_ =
    Ok
      { Keeper_oauth_discovery.resource = "https://mcp.example.com/v1/mcp"
      ; issuer = "https://auth.example.com"
      ; authorize_url = https "https://auth.example.com/authorize"
      ; token_url = https "https://auth.example.com/oauth/token"
      ; registration_url = Not_offered
      ; revocation_endpoint = Not_offered
      ; scopes_supported = []
      ; token_endpoint_auth_methods_supported = []
      ; iss_parameter_supported = false
      ; supports_public_cimd = false
      ; supports_pkce_s256 = true
      }
  in
  let transports = { transports with Identity_tools.token_post; discover } in
  let read_guide () = completed (handle ~base_path ~transports (read "skill://x/guide")) in
  sibling := Some (fun () -> ignore (read_guide () : Execution.t));
  let execution = read_guide () in
  check (Alcotest.int) "one renewal" 1 !renewals;
  check (Alcotest.int) "each read was sent twice: once refused, once answered" 4 (count sent "resources/read");
  check (Alcotest.bool) "the answer is the document" true
    (contains ~needle:"the guide" execution.Execution.raw_output)
;;

let () =
  Alcotest.run "keeper_identity_resource"
    [ ( "document",
        [ Alcotest.test_case "a text document reaches the model inline" `Quick
            test_a_text_document_reaches_the_model_inline
        ; Alcotest.test_case "a blob document is kept as a byte artifact" `Quick
            test_a_blob_document_is_kept_as_a_byte_artifact
        ; Alcotest.test_case "a long document gives its beginning and a marker" `Quick
            test_a_long_document_gives_its_beginning_and_a_marker
        ] )
    ; ( "admission",
        [ Alcotest.test_case "the arguments are read strictly" `Quick test_the_arguments_are_read_strictly
        ; Alcotest.test_case "a service this Keeper is not attached to is refused before any session" `Quick
            test_a_service_this_keeper_is_not_attached_to_is_refused_before_any_session
        ; Alcotest.test_case "an undeclared service is refused" `Quick test_an_undeclared_service_is_refused
        ; Alcotest.test_case "a switched off service is not read" `Quick test_a_switched_off_service_is_not_read
        ; Alcotest.test_case "a service whose tools the profile keeps none of is not read" `Quick
            test_a_service_whose_tools_the_profile_keeps_none_of_is_not_read
        ] )
    ; ( "session",
        [ Alcotest.test_case "a read reaches the service and answers with the document" `Quick
            test_a_read_reaches_the_service_and_answers_with_the_document
        ; Alcotest.test_case "a listing names every address" `Quick test_a_listing_names_every_address
        ; Alcotest.test_case "a server that publishes no resources is asked nothing but the session" `Quick
            test_a_server_that_publishes_no_resources_is_refused_before_the_request
        ; Alcotest.test_case "a read names its account when the Keeper holds several" `Quick
            test_a_read_names_its_account_when_the_keeper_holds_several
        ; Alcotest.test_case "an account whose catalog does not read is not read" `Quick
            test_an_account_whose_catalog_does_not_read_is_not_read
        ; Alcotest.test_case "text addressed to the assistant alone stays out of what a person reads" `Quick
            test_text_addressed_to_the_assistant_alone_stays_out_of_what_a_person_reads
        ; Alcotest.test_case "a failed read never speaks of an effect" `Quick
            test_a_failed_read_never_speaks_of_an_effect
        ; Alcotest.test_case "a status from the service says whether the same read can answer" `Quick
            test_a_status_from_the_service_says_whether_the_same_read_can_answer
        ; Alcotest.test_case "a refused credential after the read renews once and sends it again" `Quick
            test_a_refused_credential_after_the_read_is_renewed_once_and_the_read_sent_again
        ; Alcotest.test_case "a refusal after a sibling renewed uses the sibling's token" `Quick
            test_a_refusal_that_arrives_after_a_sibling_renewed_uses_the_siblings_token
        ; Alcotest.test_case "a refusal after a proactive renewal is cleared by one more" `Quick
            test_a_refusal_after_a_proactive_renewal_is_cleared_by_one_more
        ] )
    ]
;;
