module Actions = Server_runtime_setup_actions
let save path text = Out_channel.with_open_bin path (fun channel -> output_string channel text)
(* #51793: a missing runtime.toml and one that does not parse are told apart
   for the operator, while the person gets one sentence for both. *)
let test_unread_configuration_keeps_its_reason () = Eio_main.run (fun _env -> Eio.Switch.run (fun sw ->
  let base=Filename.temp_dir "masc-web-setup-unread-" "" |> Unix.realpath in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
  let masc=Common.masc_dir_from_base_path ~base_path:base in Unix.mkdir masc 0o700;
  let config=Filename.concat masc "config" in Unix.mkdir config 0o700;
  let runtime=Filename.concat config "runtime.toml" in
  (* The ring of a fresh process is empty and since_seq is exclusive, so a
     cursor is passed only when the ring already held an entry. *)
  let unread expected_kind =
    let baseline=match Log.Ring.recent ~limit:1 () with
      | (entry : Log.Ring.entry) :: _ -> Some entry.seq | [] -> None in
    let reason=match Actions.config ~base_path:base with
      | Ok _ -> Alcotest.fail "an unusable runtime.toml was parsed"
      | Error (Actions.Configuration_unavailable reason) -> reason
      | Error error -> Alcotest.fail (Actions.error_message error) in
    let warnings=Log.Ring.recent ?since_seq:baseline ~module_filter:"Server"
      ~min_level:(Log.level_to_int Log.Warn) () in
    let open Yojson.Safe.Util in
    Alcotest.check (Alcotest.list (Alcotest.pair Alcotest.string Alcotest.string))
      "the operator log names the file and the reason once" [runtime,expected_kind]
      (List.map (fun (entry : Log.Ring.entry) ->
         entry.details |> member "path" |> to_string, entry.details |> member "reason" |> to_string) warnings);
    reason in
  let missing=unread "unreadable" in
  (match missing with
   | Actions.Unreadable _ -> ()
   | Actions.Unparsable _ -> Alcotest.fail "a missing runtime.toml was reported as unparsable");
  save runtime "[runtime\ndefault = \n";
  let broken=unread "unparsable" in
  (match broken with
   | Actions.Unparsable _ -> ()
   | Actions.Unreadable _ -> Alcotest.fail "a runtime.toml with a syntax error was reported as unreadable");
  List.iter (fun reason ->
    let error=Actions.Configuration_unavailable reason in
    Alcotest.check Alcotest.string "the person gets the same sentence for either reason"
      "The workspace configuration could not be read." (Actions.error_message error)) [missing;broken]))

(* The inventory and the login declaration read one source: every provider
   the inventory offers for setup names the protocol it declares, and each
   ACP driver resolves to its official login client. *)
let test_inventory_and_login_single_source_gemini_vertex_acp () = Eio_main.run (fun _env -> Eio.Switch.run (fun sw ->
  let base=Filename.temp_dir "masc-setup-inventory-" "" |> Unix.realpath in
  Eio.Switch.on_release sw (fun () -> Fs_compat.remove_tree base);
  let runtime=Filename.concat base "runtime.toml" in
  let spec=Runtime_setup_spec.of_json (`Assoc ["choice",`String "codex";"model",`String "old";
    "max_context",`Int 1024;"tools",`Bool true;"streaming",`Bool true]) |> Result.get_ok in
  let rendered=Runtime_setup_spec.render spec in
  save runtime ("[runtime]\ndefault = " ^ Yojson.Safe.to_string (`String rendered.runtime_id) ^ "\n"
    ^ rendered.runtime_toml ^ {|
[providers.gemini]
display-name = "Google Gemini"
protocol = "gemini-http"
endpoint = "https://generativelanguage.googleapis.com/v1beta"

[providers.vertex_gemini]
display-name = "Vertex AI Gemini"
protocol = "vertex-gemini"
endpoint = "https://us-central1-aiplatform.googleapis.com/v1/projects/demo/locations/us-central1/publishers/google"

[providers.vibe_acp]
display-name = "Mistral Vibe"
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"
is-non-interactive = true

[providers.kimi_acp]
display-name = "Kimi Code"
protocol = "acp"
driver = "kimi_code"
command = "kimi"
is-non-interactive = true

[providers.antigravity_acp]
display-name = "Antigravity ACP"
protocol = "acp"
driver = "antigravity"
command = "agy"
is-non-interactive = true
|});
    let cfg = Runtime_toml.parse_file runtime |> Result.get_ok in
    let inv = Runtime_wizard_inventory.to_json cfg in
    let open Yojson.Safe.Util in
    let rows = inv |> member "integrations" |> to_list in
    let row_of id =
      List.find (fun r -> r |> member "id" |> to_string = id) rows
    in
    List.iter (fun (id, expected_proto) ->
      let row = row_of id in
      let support = row |> member "setup_support" |> to_string in
      Alcotest.check Alcotest.bool (id ^ " supported in inventory (got " ^ support ^ ")") true
        (support = "new_connection" || support = "existing_binding");
      Alcotest.check Alcotest.string (id ^ " protocol in inventory") expected_proto
        (row |> member "protocol" |> to_string))
      [ "gemini", "gemini-http"
      ; "vertex_gemini", "vertex-gemini"
      ; "vibe_acp", "acp"
      ; "kimi_acp", "acp"
      ; "antigravity_acp", "acp"
      ];
    List.iter (fun (id, expected_client) ->
      match Actions.login_target_of_config cfg ~integration_id:id with
      | Ok target ->
        Alcotest.check Alcotest.bool (id ^ " login_target client matches") true
          (target.client = expected_client)
      | Error err ->
        Alcotest.fail (id ^ " login_target_of_config failed: " ^ Actions.error_message err))
      [ "vibe_acp", Runtime_setup_login_client.Mistral_vibe
      ; "kimi_acp", Runtime_setup_login_client.Kimi_code
      ; "antigravity_acp", Runtime_setup_login_client.Antigravity_acp
      ]))

let () = Alcotest.run "setup actions" ["runtime.toml and login",[
  Alcotest.test_case "unusable runtime.toml keeps its reason behind one sentence" `Quick test_unread_configuration_keeps_its_reason;
  Alcotest.test_case "single-source inventory & login for Gemini, Vertex, and ACP drivers" `Quick test_inventory_and_login_single_source_gemini_vertex_acp]]
